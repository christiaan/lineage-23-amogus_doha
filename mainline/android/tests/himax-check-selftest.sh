#!/bin/bash
# Selftest for mainline/android/himax-check.sh (doha_android#237). No phone:
# fake adb, fastboot and ACM capture, fake boot images built here.
# Run: mainline/android/himax-check.sh selftest
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT=$HERE/../himax-check.sh
FIX=$HERE/fixtures/himax
. "$HERE/../lib/doha-test.sh"
DOHA_PASS=0 DOHA_FAIL=0
S=HIMAXUNIT1
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/img"

# ---- fake tools -----------------------------------------------------------------
cat > "$T/bin/fastboot" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")")
echo "$*" >> "$t/log.fastboot"
[ "$1" = -s ] && { [ "$2" = "$(cat "$t/serial")" ] || { echo "< waiting for $2 >" >&2; exit 1; }; shift 2; }
case $1 in
devices) [ -e "$t/fb_present" ] && printf '%s\tfastboot\n' "$(cat "$t/serial")"; exit 0 ;;
getvar) case $2 in
	# like the real loader (2026-12-27): no "unlocked", but a securestate;
	# with $t/unlocked it answers "unlocked" as other loaders do
	unlocked) if [ -e "$t/unlocked" ]; then echo "unlocked: $(cat "$t/unlocked")" >&2; else echo "(bootloader) unlocked: not found" >&2; fi ;;
	securestate) echo "securestate: $(cat "$t/securestate" 2>/dev/null || echo flashing_unlocked)" >&2 ;;
	current-slot) echo "current-slot: a" >&2 ;;
	product) echo "product: doha" >&2 ;;
	esac; echo "Finished. Total time: 0.001s" >&2; exit 0 ;;
boot) if [ -e "$t/bootfail" ]; then echo "FAILED (remote: 'unknown command')" >&2; exit 1; fi
	touch "$t/booted"; printf "Sending 'boot.img' (1 KB) OKAY\nBooting OKAY\nFinished. Total time: 0.5s\n" >&2; exit 0 ;;
*) echo "fake fastboot: unexpected $*" >&2; exit 1 ;;
esac
FAKE
cat > "$T/bin/adb" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")")
echo "$*" >> "$t/log.adb"
[ "$1" = -s ] && { [ "$2" = "$(cat "$t/serial")" ] || { echo "error: device '$2' not found" >&2; exit 1; }; shift 2; }
case "$*" in
devices) printf 'List of devices attached\r\n'; [ -e "$t/adb_present" ] && printf '%s\tdevice\r\n' "$(cat "$t/serial")"; printf '\r\n' ;;
"reboot bootloader") rm -f "$t/adb_present"; touch "$t/fb_present" ;;
*) echo "fake adb: unexpected $*" >&2; exit 1 ;;
esac
FAKE
# capture OUT SECS: waits for the boot, then writes the fixture line by line
cat > "$T/bin/capture" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")")
for i in $(seq 1 100); do [ -e "$t/booted" ] && break; sleep 0.1; done
f=$(cat "$t/fixture")
[ "$f" = none ] && { echo "no /dev/ttyACM0 after 120 s" > "$1"; exit 1; }
: > "$1"
while IFS= read -r l; do printf '%s\n' "$l" >> "$1"; sleep 0.03; done < "$f"
FAKE
chmod +x "$T/bin/"*

# ---- fake images -----------------------------------------------------------------
# mkimg OUT JSON: v0-4 header, cmdline, ramdisk compression, cpio entries
# ["name", "elf"|"file"|"link"|"dir", "content"].
mkimg() {
	python3 -I - "$1" "$2" <<'PY'
import gzip, json, lzma, struct, sys
out, spec = sys.argv[1], json.loads(sys.argv[2])
page = 4096
def cpio(entries):
    b = b""; ino = 1
    for name, kind, content in entries + [["TRAILER!!!", "file", ""]]:
        mode = {"elf": 0o100755, "file": 0o100644, "link": 0o120777, "dir": 0o40755}[kind]
        body = (b"\x7fELF" if kind == "elf" else b"") + content.encode()
        if kind == "dir": body = b""
        n = name.encode() + b"\0"
        h = b"070701" + b"".join(b"%08x" % v for v in (ino, mode, 0, 0, 1, 0, len(body), 0, 0, 0, 0, len(n), 0))
        b += h + n; b += b"\0" * (-len(b) % 4); b += body; b += b"\0" * (-len(b) % 4); ino += 1
    return b + b"\0" * (-len(b) % 512)
rd = cpio(spec["files"])
c = spec.get("comp", "xz")
if c == "xz": rd = lzma.compress(rd, check=lzma.CHECK_CRC32)
elif c == "gz": rd = gzip.compress(rd)
elif c == "lz4": rd = b"\x02\x21\x4c\x18" + rd
kern = b"KERNEL" * 1000
cmd = spec["cmdline"].encode()
hv = spec.get("hv", 2)
hdr = bytearray(page)
hdr[0:8] = b"ANDROID!"
if hv >= 3:
    struct.pack_into("<4I", hdr, 8, len(kern), len(rd), 0, 4096)
    struct.pack_into("<I", hdr, 40, hv); hdr[44:44 + len(cmd)] = cmd
else:
    struct.pack_into("<10I", hdr, 8, len(kern), 0x8000, len(rd), 0x1000000, 0, 0, 0x100, page, hv, 0)
    hdr[64:64 + min(len(cmd), 512)] = cmd[:512]
    hdr[608:608 + max(0, len(cmd) - 512)] = cmd[512:]
def pad(b): return b + b"\0" * (-len(b) % page)
data = bytes(hdr) + pad(kern) + pad(rd)
if spec.get("raw"): data = b"not a boot image at all" * 10
open(out, "wb").write(data)
PY
}
BASE_CMD="fbcon=font:TER16x32 ignore_loglevel printk.devkmsg=on clk_ignore_unused pd_ignore_unused regulator_ignore_unused panic=10 rdinit=/init ssbd=force-off msm.separate_gpu_kms=1"
INIT='["init","elf","doha test init /dev/kmsg /dev/ttyGS0 /sys/class/typec/port0/data_role HOLD 180"]'
FW='["lib","dir",""],["lib/firmware","dir",""],["lib/firmware/ds_Himax_firmware.bin","file","HXFW"]'
BIN='["bin","dir",""],["bin/tinymix","elf","tinymix"],["bin/qrtr-lookup","elf","qrtr"]'
img() { # name cmdline files-json-fragment [extra json keys]
	mkimg "$T/img/$1.img" "{\"cmdline\": \"$2\", \"files\": [$3]${4:+, $4}}"
}
img good "$BASE_CMD" "$INIT,$FW,$BIN"
img ds "$BASE_CMD doha.panel=ds doha.blanktest" "$INIT,$FW,$BIN"
img gz "$BASE_CMD" "$INIT,$FW" '"comp": "gz"'

# refused images: name, cmdline, files, extra keys, the expected REFUSE text
REFUSED=(
	"timer|$BASE_CMD androidboot.doha.timeout=600|$INIT,$FW||androidboot.doha.timeout"
	"slot|$BASE_CMD androidboot.slot_suffix=_b|$INIT,$FW||androidboot.slot_suffix"
	"chgon|$BASE_CMD doha.chgon|$INIT,$FW||doha.chgon"
	"nordinit|${BASE_CMD/rdinit=\/init /}|$INIT,$FW||no rdinit=/init"
	"fbimg|$BASE_CMD msm.modeset=0|$INIT,$FW||msm.modeset=0"
	"android|$BASE_CMD|[\"init\",\"link\",\"system/bin/init\"],[\"system\",\"dir\",\"\"],[\"system/bin/init\",\"elf\",\"x\"],[\"fstab.qcom\",\"file\",\"/dev/block/by-name/userdata /data f2fs\"],[\"init.rc\",\"file\",\"on boot\"],$FW||fstab.qcom"
	"initlink|$BASE_CMD|[\"init\",\"link\",\"bin/x\"],$FW||not a regular file"
	"returnsh|$BASE_CMD|$INIT,$FW,[\"vendor\",\"dir\",\"\"],[\"vendor/bin/doha_return.sh\",\"file\",\"#!/bin/sh\"]||doha_return"
	"rmtfs|$BASE_CMD|$INIT,$FW,$BIN,[\"bin/rmtfs\",\"elf\",\"rmtfs\"]||bin/rmtfs"
	"sensors|$BASE_CMD|$INIT,$FW,$BIN,[\"bin/hexagonrpcd\",\"elf\",\"h\"]||not in the allowed /bin set"
	"blockstr|$BASE_CMD|[\"init\",\"elf\",\"open /dev/block/by-name/userdata\"],$FW||contains '/dev/block'"
	"datastr|$BASE_CMD|[\"init\",\"elf\",\"mount f2fs on /data/\"],$FW||contains '/data/'"
	"nofw|$BASE_CMD|$INIT,$BIN||no ds_Himax_firmware.bin"
	"hv4|$BASE_CMD|$INIT,$FW|\"hv\": 4|boot header version 4"
	"hv3|$BASE_CMD|$INIT,$FW|\"hv\": 3|boot header version 3"
	"rmtfs-sbin|$BASE_CMD|$INIT,$FW,[\"usr/sbin/rmtfs\",\"elf\",\"rmtfs\"]||usr/sbin/rmtfs"
	"tqftp|$BASE_CMD|$INIT,$FW,[\"usr/bin/tqftpserv\",\"elf\",\"t\"]||usr/bin/tqftpserv"
	"hexrpc-usr|$BASE_CMD|$INIT,$FW,[\"usr/bin/hexagonrpcd\",\"elf\",\"h\"]||usr/bin/hexagonrpcd"
	"ssc-opt|$BASE_CMD|$INIT,$FW,[\"opt/ssc-stream\",\"elf\",\"s\"]||opt/ssc-stream"
	"returnprop|$BASE_CMD debug.doha.return=1|$INIT,$FW||debug.doha.return"
	"scriptdev|$BASE_CMD|$INIT,$FW,[\"etc/x.sh\",\"file\",\"#!/bin/sh\\ndd of=/dev/sda\"]||contains '/dev/sd'"
	"lz4|$BASE_CMD|$INIT,$FW|\"comp\": \"lz4\"|not readable here"
	"raw|$BASE_CMD|$INIT,$FW|\"raw\": 1|no ANDROID! boot image magic"
)
for r in "${REFUSED[@]}"; do
	IFS='|' read -r n c f x w <<< "$r"
	img "r-$n" "$c" "$f" "$x"
done

# ---- runner -------------------------------------------------------------------------
# hc ANSWERS FIXTURE ARGS...: runs the script with the fakes (state files set
# before), stdin = ANSWERS; sets RC, OUT (combined output), TXT (check.txt).
RUNN=0
hc() {
	local ans=$1 fx=$2; shift 2
	RUNN=$((RUNN + 1))
	echo "$fx" > "$T/fixture"; rm -f "$T/booted"
	printf '%b' "$ans" > "$T/answers"
	env -u ANDROID_SERIAL -u DOHA_SERIAL -u S -u SERIAL ${HC_ENV:-} \
		PATH="$T/bin:$PATH" DOHA_LOGS="$T/logs" HC_CAPTURE="$T/bin/capture" HC_ACM_DEV="${ACMDEV:-$T/no-acm}" \
		HC_CAPTURE_SECS=10 HC_FB_WAIT=3 HC_ACM_WAIT=5 HC_LOG_WAIT=3 HC_TOUCH_WAIT=3 HC_ASK_WAIT=3 HC_POLL=0.2 \
		timeout 120 bash "$SCRIPT" "$@" < "$T/answers" > "$T/out" 2>&1
	RC=$?
	OUT=$(cat "$T/out")
	TXT=$(cat "$T/logs/r$RUNN/check.txt" 2> /dev/null)
}
reset_phone() { # fastboot-present?
	rm -f "$T/log.fastboot" "$T/log.adb" "$T/fb_present" "$T/adb_present" "$T/unlocked" "$T/securestate" "$T/bootfail"
	echo "$S" > "$T/serial"
	[ "${1:-1}" = 1 ] && touch "$T/fb_present"
	: > "$T/log.fastboot"; : > "$T/log.adb"
}
calls() { cat "$T/log.fastboot" "$T/log.adb" | grep -cv '^devices$'; }
has() { printf '%s\n' "$1" | grep -q -- "$2"; }
check() { # name cond-result(0/1)
	if [ "$2" = 0 ]; then doha_pass "$1"; else doha_fail "$1"; printf '%s\n' "$OUT" | tail -6 | sed 's/^/    /'; fi
}

# ---- argument and serial refusals: no phone call at all -------------------------------
reset_phone
hc '' good "$T/img/good.img"; check "usage without flag refused" "$([ $RC = 2 ] && [ "$(calls)" = 0 ] && has "$OUT" "refusing: pass --i-have-the-owners-ok" ; echo $?)"
HC_ENV="DOHA_SERIAL=$S" hc '' good --run r$((RUNN + 1)) "$T/img/good.img"
check "missing --i-have-the-owners-ok refused, no call" "$([ $RC = 2 ] && [ "$(calls)" = 0 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
for ser in unset TESTUNIT01 TESTOTHER1; do
	e=; [ $ser = unset ] || e="DOHA_SERIAL=$ser"
	HC_ENV=$e hc '' good --i-have-the-owners-ok "$T/img/good.img"
	check "serial $ser refused, no adb/fastboot call" "$([ $RC = 2 ] && [ ! -s "$T/log.fastboot" ] && [ ! -s "$T/log.adb" ] && has "$OUT" "refusing serial"; echo $?)"
done
HC_ENV="DOHA_SERIAL=$S ANDROID_SERIAL=TESTUNIT01" hc '' good --i-have-the-owners-ok "$T/img/good.img"
check "ANDROID_SERIAL disagreeing refused" "$([ $RC = 2 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"

# ---- refused images: exit 3, no phone call -------------------------------------------
for r in "${REFUSED[@]}"; do
	IFS='|' read -r n c f x w <<< "$r"
	reset_phone
	HC_ENV="DOHA_SERIAL=$S" hc 'boot\ny\n' good --i-have-the-owners-ok "$T/img/r-$n.img"
	check "image $n refused ($w), no phone call" "$([ $RC = 3 ] && [ ! -s "$T/log.fastboot" ] && [ ! -s "$T/log.adb" ] && has "$OUT" "REFUSE: .*$w"; echo $?)"
done
for n in good ds gz; do
	bash "$SCRIPT" --inspect "$T/img/$n.img" > "$T/insp" 2>&1
	check "image $n accepted by --inspect" "$([ $? = 0 ] && grep -q 'image OK' "$T/insp"; echo $?)"
done

# ---- phone runs ------------------------------------------------------------------------
allowed_calls() { # every fake call is one of the allowed shapes
	! grep -v -E "^(devices|-s $S getvar (unlocked|securestate|current-slot|product)|-s $S boot $T/img/[a-z0-9-]+\.img)$" "$T/log.fastboot" | grep -q . &&
	! grep -v -E "^(devices|-s $S reboot bootloader)$" "$T/log.adb" | grep -q .
}
reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\ny\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "good: exit 0" "$([ $RC = 0 ]; echo $?)"
for c in acm_log variant panel_selector panel_probe panel_visible touch_probe touch_event touch_firmware returned; do
	check "good: PASS $c" "$(has "$TXT" "^PASS $c:"; echo $?)"
done
check "good: one boot call, pinned to the serial" "$([ "$(grep -c "^-s $S boot $T/img/good.img$" "$T/log.fastboot")" = 1 ]; echo $?)"
check "good: only devices/getvar/boot, no adb call but devices" "$(allowed_calls && ! grep -qv '^devices$' "$T/log.adb"; echo $?)"
check "good: tells the owner how the phone returns" "$(has "$OUT" "boot its own OS" && has "$OUT" "Nothing was written"; echo $?)"

reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\nn\n' "$FIX/dark-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "dark panel: exit 1" "$([ $RC = 1 ]; echo $?)"
for c in panel_probe panel_visible touch_event touch_firmware; do check "dark panel: FAIL $c" "$(has "$TXT" "^FAIL $c:"; echo $?)"; done
for c in variant touch_probe; do check "dark panel: PASS $c" "$(has "$TXT" "^PASS $c:"; echo $?)"; done
check "dark panel: Panel not on quoted" "$(has "$TXT" "Panel not on after init"; echo $?)"
check "dark panel: allowed calls only" "$(allowed_calls; echo $?)"

reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\ny\n' "$FIX/unknown-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "unknown panel: FAIL variant, hint to image b" "$([ $RC = 1 ] && has "$TXT" "^FAIL variant:.*himax-237b"; echo $?)"
check "unknown panel: FocalTech bound is a touch_probe FAIL" "$(has "$TXT" "^FAIL touch_probe: the FocalTech"; echo $?)"

reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\ny\n' "$FIX/ds-override-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/ds.img"
check "doha.panel=ds image: selector PASS from doha.panel" "$([ $RC = 0 ] && has "$TXT" '^PASS panel_selector: from doha.panel "ds"'; echo $?)"
reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\ny\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/ds.img"
check "doha.panel=ds image, override not seen: selector FAIL" "$(has "$TXT" "^FAIL panel_selector:"; echo $?)"

reset_phone; echo no > "$T/unlocked"
HC_ENV="DOHA_SERIAL=$S" hc 'boot\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "locked boot loader: exit 4, no boot call" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"

for v in flashing_locked oem_locked; do
	reset_phone; echo $v > "$T/securestate"
	HC_ENV="DOHA_SERIAL=$S" hc 'boot\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
	check "securestate $v: exit 4, no boot call" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
done

reset_phone 0; touch "$T/adb_present"
HC_ENV="DOHA_SERIAL=$S" hc 'y\nboot\ny\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "own OS with adb: owner y gives reboot bootloader, then the run" "$([ $RC = 0 ] && grep -qx "\-s $S reboot bootloader" "$T/log.adb" && allowed_calls; echo $?)"
reset_phone 0; touch "$T/adb_present"
HC_ENV="DOHA_SERIAL=$S" hc 'n\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "own OS with adb: owner n, no reboot, exit 4" "$([ $RC = 4 ] && ! grep -q reboot "$T/log.adb" && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
reset_phone 0
HC_ENV="DOHA_SERIAL=$S" hc '' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "phone not found: exit 4, no getvar" "$([ $RC = 4 ] && [ "$(calls)" = 0 ]; echo $?)"

reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'no\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "owner does not type boot: exit 4, no boot call" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
reset_phone; touch "$T/acm-busy"
ACMDEV=$T/acm-busy HC_ENV="DOHA_SERIAL=$S" hc 'boot\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "ACM port already present: exit 4, no boot call" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
reset_phone; touch "$T/bootfail"
HC_ENV="DOHA_SERIAL=$S" hc 'boot\n' "$FIX/good-acm.txt" --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "boot not accepted: exit 4 with the way back" "$([ $RC = 4 ] && has "$OUT" "Power on START"; echo $?)"
reset_phone
HC_ENV="DOHA_SERIAL=$S" hc 'boot\nn\n' none --i-have-the-owners-ok --run r$((RUNN + 1)) "$T/img/good.img"
check "no ACM log: FAIL acm_log, exit 1" "$([ $RC = 1 ] && has "$TXT" "^FAIL acm_log:"; echo $?)"

# ---- wrappers refuse other verbs at run time -------------------------------------------
reset_phone
(
	PATH=$T/bin:$PATH; . "$SCRIPT"; IMG=$T/img/good.img
	for v in "flash boot x" "erase userdata" "set_active b" "oem x" "flashing lock" "-w" "update x" "reboot" "boot $T/img/r-timer.img" "getvar"; do
		# shellcheck disable=SC2086
		fb $v > /dev/null 2>&1; [ $? = 99 ] || echo "fb $v not refused"
	done
	for v in "reboot recovery" "reboot sideload" "reboot" "shell cat /proc/cmdline" "root" "push a b" "sideload x"; do
		# shellcheck disable=SC2086
		ab $v > /dev/null 2>&1; [ $? = 99 ] || echo "ab $v not refused"
	done
) > "$T/wr" 2>&1
check "fb/ab wrappers refuse every other verb, nothing reaches the tools" "$([ ! -s "$T/wr" ] && [ ! -s "$T/log.fastboot" ] && [ ! -s "$T/log.adb" ]; echo $?)"

# ---- no forbidden verb outside the refusal list ----------------------------------------
re=$(sed -n "s/^FORBIDDEN_RE='\(.*\)'$/\1/p" "$SCRIPT")
check "FORBIDDEN_RE found in the script" "$([ -n "$re" ]; echo $?)"
outside=$(sed '/^# ---- BEGIN REFUSAL LIST/,/^# ---- END REFUSAL LIST/d' "$SCRIPT" | grep -n -i -E "$re")
check "no forbidden verb outside the refusal list" "$([ -z "$outside" ]; echo $?)"
[ -n "$outside" ] && printf '    %s\n' "$outside"
inside=$(sed -n '/^# ---- BEGIN REFUSAL LIST/,/^# ---- END REFUSAL LIST/p' "$SCRIPT" | grep -c -i -E "$re")
check "the grep does see the words inside the list ($inside lines)" "$([ "$inside" -ge 5 ]; echo $?)"
# mutation: the same grep catches a forbidden call added outside the list
for m in 'fb erase userdata' 'timeout 30 adb -s "$S" reboot recovery' 'fastboot -w' 'adb shell rm x' 'sh /vendor/bin/doha_return.sh'; do
	{ cat "$SCRIPT"; printf '%s\n' "$m"; } | sed '/^# ---- BEGIN REFUSAL LIST/,/^# ---- END REFUSAL LIST/d' | grep -q -i -E "$re"
	check "the grep catches an added '$m'" "$?"
done
check "the script never names test-boot.sh outside the list" "$(sed '/^# ---- BEGIN REFUSAL LIST/,/^# ---- END REFUSAL LIST/d' "$SCRIPT" | grep -q 'test-boot'; [ $? = 1 ]; echo $?)"

doha_summary "himax-check.sh selftest"
