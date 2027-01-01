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
	serialno) echo "serialno: $(cat "$t/fbserial" 2>/dev/null || cat "$t/serial")" >&2 ;;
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
# link OUT CMDS SECS: the session image. $t/session holds "step:result" lines
# that replace the good answers; "none" there means that it never shows up.
cat > "$T/bin/link" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")") out=$1 seq=100
for i in $(seq 1 100); do [ -e "$t/booted" ] && break; sleep 0.1; done
grep -q '^none' "$t/session" && exec sleep 20
o() { seq=$((seq + 1)); printf '6,%s,1000,-;%s\n' "$seq" "$*" >> "$out"; }
v=$(sed -n 's/^variant://p' "$t/session")
o "doha-variant: ${v:-DS HX83112A} panel and touchscreen, from /chosen/mmi,panel_name \"x\""
o "doha5: hx6: ready"
done=0
while :; do
	while read -r _ n cmd arg; do
		[ "$n" -gt "$done" ] || continue
		done=$n
		[ "$cmd" = bye ] && { o "doha5: hx6: ack $n bye"; o "doha5: hx6: bye: init: rebooting"; touch "$t/adb_present"; sleep 20; exit; }
		o "doha5: hx6: ack $n $cmd"
		r=$(sed -n "s/^$cmd://p" "$t/session")
		[ "$r" = hang ] && exec sleep 20
		case $cmd in
		facts) o "doha5: hx6: block devices:$(sed -n 's/^block://p' "$t/session") loop0"; o "doha5: hx6: cmdline androidboot.serialno=(not shown)" ;;
		camera) o "s5k2x5 11-0010: chip ID 0x2185"; o "s5kgm1 10-0010: $(sed -n 's/^gm1://p' "$t/session" | grep . || echo 'chip ID 0x08d1')" ;;
		audio) o "doha5: hx6: sound: microphone: rms 90, peak 700, best 1 kHz share of a 100 ms block 88%" ;;
		suspend) for i in 1 2 3; do o "doha5: hx6: suspend: round $i: slept, 10 s on the RTC"; done; seq=100
			for i in 1 2 3; do o "doha5: hx6: replayed"; done; seq=200 ;;
		esac
		o "doha5: hx6: done $n $cmd ${r:-ok}"
	done < "$2"
	sleep 0.1
done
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
SES_CMD="$BASE_CMD initcall_blacklist=sdhci_msm_driver_init doha.himax6=1500"
KO='["lib/modules","dir",""],["lib/modules/qcom_pmi632_charger.ko","elf","ko"],["lib/modules/s5kgm1.ko","elf","ko"]'
img ses "$SES_CMD" "$INIT,$FW,$BIN,$KO"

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
	"pmicwdt|$BASE_CMD pm8916_wdt.keep_in_suspend=60|$INIT,$FW||pm8916_wdt.keep_in_suspend"
	"pmicwdt-init|$BASE_CMD|[\"init\",\"elf\",\"/sys/module/pm8916_wdt/parameters/keep_in_suspend\"],$FW||contains 'keep_in_suspend'"
	"wdtdev|$BASE_CMD|[\"init\",\"elf\",\"/dev/watchdog1\"],$FW||contains '/dev/watchdog'"
	"chgctl|$BASE_CMD qcom_pmi632_charger.allow_control=1|$INIT,$FW||allow_control"
	"wallchg|$BASE_CMD qcom_pmi632_charger.wall_charge=1|$INIT,$FW||wall_charge"
	"modemfw|$BASE_CMD|$INIT,$FW,[\"lib/firmware/modem.mdt\",\"file\",\"m\"]||modem.mdt"
	"efs|$BASE_CMD|$INIT,$FW,[\"efs\",\"dir\",\"\"]||ramdisk has efs"
	"module|$BASE_CMD|$INIT,$FW,[\"lib/modules/sdhci-msm.ko\",\"elf\",\"k\"]||not in the allowed set"
	"ses-emmc|$BASE_CMD doha.himax6=1500|$INIT,$FW||the eMMC driver would run"
	"ses-long|$SES_CMD doha.himax6=7200|$INIT,$FW||restarts within"
	"ses-never|$BASE_CMD initcall_blacklist=sdhci_msm_driver_init doha.himax6=0|$INIT,$FW||restarts within"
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
		PATH="$T/bin:$PATH" DOHA_LOGS="$T/logs" HC_CAPTURE="$T/bin/capture" HC_SESSION_LINK="$T/bin/link" HC_SESSION_GLOB="${SESGLOB:-$T/no-session*}" HC_ACK_WAIT=2 HC_BACK_WAIT=3 HC_ACM_DEV="${ACMDEV:-$T/no-acm}" \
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
for n in good ds gz ses; do
	bash "$SCRIPT" --inspect "$T/img/$n.img" > "$T/insp" 2>&1
	check "image $n accepted by --inspect" "$([ $? = 0 ] && grep -q 'image OK' "$T/insp"; echo $?)"
done

# ---- phone runs ------------------------------------------------------------------------
allowed_calls() { # every fake call is one of the allowed shapes
	! grep -v -E "^(devices|-s $S getvar (unlocked|securestate|current-slot|product|serialno)|-s $S boot $T/img/[a-z0-9-]+\.img)$" "$T/log.fastboot" | grep -q . &&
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

# ---- the step-by-step session --------------------------------------------------------
TU=TESTUNIT01
ses() { # serial session-lines answers args...
	local ser=$1 lines=$2 ans=$3; shift 3
	reset_phone; echo "$ser" > "$T/serial"; printf '%b' "$lines" > "$T/session"
	HC_ENV="DOHA_SERIAL=${ENVSER:-$ser}" hc "$ans" - --session --run r$((RUNN + 1)) "$@"
}
ALLYES='boot\ny\n\ny\n\ny\n\n\ny\n\ny\n'
OK=--i-have-the-owners-ok
ses $S '' "$ALLYES" $OK "$T/img/ses.img"
check "session: all steps pass, exit 0" "$([ $RC = 0 ] && ! has "$TXT" '^\(FAIL\|SKIP\)' && has "$TXT" '^PASS suspend' && has "$TXT" '^PASS camera_s5kgm1' && has "$TXT" '^PASS no_storage' && has "$TXT" '^PASS returned'; echo $?)"
check "session: allowed calls only" "$(allowed_calls; echo $?)"
check "session: every record once in log-once.txt" "$([ "$(cut -d, -f2 "$T/logs/r$RUNN/log-once.txt" | sort | uniq -d | wc -l)" = 0 ] && [ -s "$T/logs/r$RUNN/log-once.txt" ]; echo $?)"
check "session: steps sent in order, sleep last" "$([ "$(awk '{ print $3 }' "$T/logs/r$RUNN/commands.txt" | uniq | tr '\n' ' ')" = 'facts bright blank touch camera audio suspend bye ' ]; echo $?)"
ses $S 'touch:FAIL max=3 contacts=3 outside=0\ngm1:chip ID 0x0000, expected 0x08d1\n' "$ALLYES" $OK "$T/img/ses.img"
check "session: three fingers and a wrong sensor fail, the rest goes on" "$([ $RC = 1 ] && has "$TXT" '^FAIL multitouch.*max=3' && has "$TXT" '^FAIL camera_s5kgm1' && has "$TXT" '^PASS suspend'; echo $?)"
ses $S 'block: mmcblk0\n' "$ALLYES" $OK "$T/img/ses.img"
check "session: a visible eMMC stops it at once" "$([ $RC = 1 ] && has "$TXT" '^FAIL no_storage' && ! grep -q bright "$T/logs/r$RUNN/commands.txt" && grep -q bye "$T/logs/r$RUNN/commands.txt"; echo $?)"
ses $S '' 'boot\ny\ns\nq\n' $OK "$T/img/ses.img"
check "session: s skips one step, q goes to bye" "$(has "$TXT" '^SKIP bright' && has "$TXT" '^SKIP suspend' && [ "$(awk '{ print $3 }' "$T/logs/r$RUNN/commands.txt" | uniq | tr '\n' ' ')" = 'facts bye ' ]; echo $?)"
ses $S none 'boot\ny\n' $OK "$T/img/ses.img"
check "session: no link gives FAIL link and the way back" "$([ $RC = 1 ] && has "$TXT" '^FAIL link' && has "$OUT" 'about 4 minutes'; echo $?)"
ses $TU 'variant:Tianma FT8719\n' "$ALLYES" --rehearse "$T/img/ses.img"
check "rehearsal on the test unit passes and calls only that serial" "$([ $RC = 0 ] && ! grep -q "$S" "$T/log.fastboot" "$T/log.adb" && grep -q "^-s $TU boot" "$T/log.fastboot"; echo $?)"
ses $S '' "$ALLYES" --rehearse "$T/img/ses.img"
check "rehearsal with the borrowed phone's serial refused, no call" "$([ $RC = 2 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
ses $TU '' "$ALLYES" $OK "$T/img/ses.img"
check "the real run with the test unit's serial refused, no call" "$([ $RC = 2 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
ses $TU '' "$ALLYES" --rehearse $OK "$T/img/ses.img"
check "--rehearse together with the owner's ok refused" "$([ $RC = 2 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
ses $S '' "$ALLYES" $OK "$T/img/good.img"
check "--session with another image refused" "$([ $RC = 3 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
reset_phone
HC_ENV="DOHA_SERIAL=$S" hc "$ALLYES" - $OK "$T/img/ses.img"
check "a session image without --session refused" "$([ $RC = 3 ] && [ ! -s "$T/log.fastboot" ]; echo $?)"
echo OTHERPHONE > "$T/fbserial"; ses $S '' "$ALLYES" $OK "$T/img/ses.img"
check "fastboot reports another serial: refused, no boot" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
rm -f "$T/fbserial"
ENVSER=$S; ses $TU '' "$ALLYES" $OK "$T/img/ses.img"; ENVSER=
check "only the other phone is connected: refused, no boot" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"
touch "$T/ses-port"; SESGLOB="$T/ses-port*" ses $S '' "$ALLYES" $OK "$T/img/ses.img"
check "a session port already there: refused, no boot" "$([ $RC = 4 ] && ! grep -q ' boot ' "$T/log.fastboot"; echo $?)"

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
