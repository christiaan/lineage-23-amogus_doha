#!/bin/bash
# Panel and touch check on the borrowed daily-use phone (the Himax unit,
# DS HX83112A panel), doha_android#237. Written at the desk, NEVER run yet:
# the owner starts it, with the phone lent for a few minutes.
# The plan it follows is docs/mainline/HIMAX-TEST-PLAN.md, "Minute-by-minute
# checklist". Read the rules in the REFUSAL LIST block below first.
#
# Usage:
#   DOHA_SERIAL=<himax-unit> himax-check.sh --i-have-the-owners-ok [--run NAME] IMAGE
#   himax-check.sh --inspect IMAGE    desk only: image checks, no phone call
#   himax-check.sh selftest           fake adb/fastboot/ACM, no phone
#
# IMAGE must be an initramfs-only image from mainline/build.sh (boot header
# v2, ramdisk = the test init of mainline/initramfs/init.c). That init opens
# no block device and mounts nothing but pseudo filesystems; after its
# HOLD_SECONDS (180 s) it reboots by PSCI reset into the phone's active slot,
# i.e. its own OS. The script inspects the image before any phone call and
# refuses it unless it is that kind of image (see inspect_image).
#
# On the phone it runs only: `fastboot devices`, `fastboot getvar unlocked` (or `securestate`),
# `getvar current-slot`, `getvar product`, `fastboot boot IMAGE` (RAM only),
# `adb devices`, and, if the phone is on its own OS with adb authorised and
# the owner types y, `adb reboot bootloader` (reboot reason only). The
# wrappers fb() and ab() refuse anything else at run time.
# The initramfs image has no adbd: the kernel log comes over the USB ACM
# port the init sets up (mainline/acm-capture.sh, read-only on the host).
#
# Checks (PASS/FAIL/SKIP in $DOHA_LOGS/<run>/check.txt, exit 1 on any FAIL):
#   acm_log         the ACM capture started and has the kernel log
#   variant         doha-variant picked "DS HX83112A panel and touchscreen"
#   panel_selector  where the choice came from (doha.panel, mmi,panel_name or
#                   msm_drm.dsi_display0), matches the image's doha.panel
#   panel_probe     msm-kmsdrmfb took over, no "Failed to initialize panel",
#                   no "Panel not on after init"
#   panel_visible   the owner says the screen shows the init's text
#   touch_probe     "Himax HX83112A Touchscreen" registered, no probe error,
#                   the FocalTech node not bound
#   touch_event     the owner touches the screen: a `doha6: touch down` line
#                   within HC_TOUCH_WAIT s, x in 0..1079, y in 0..2279
#   touch_firmware  no firmware load / CRC / download error; the success
#                   lines are dev_dbg, so a touch event is taken as proof
#   returned        the init printed "init: rebooting" (back to its own OS)
# Exit: 0 all passed, 1 a check failed, 2 refused (arguments, serial),
# 3 image refused, 4 phone state refused (not found, locked, ACM port busy,
# boot not accepted).
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/lib/doha-test.sh"   # doha_rec*, doha_logdir only; its doha_guard is NOT used (it refuses this phone by design)

HIMAX_SERIAL=HIMAXUNIT1

# ---- BEGIN REFUSAL LIST ------------------------------------------------------
# The only part of this file where the forbidden words may appear: the
# selftest strips this block and greps the rest for them.
# Rules (CLAUDE.md, HIMAX-TEST-PLAN.md): this phone's /data is never touched.
# Never doha_return.sh or doha_timeout.sh (they wipe the first 64 MiB of
# userdata on slot _b), never the bring-up timer androidboot.doha.timeout,
# never the Android product image, never test-boot.sh. Never fastboot flash,
# erase, format, set_active, oem, flashing, -w or update. Never adb reboot to
# anything but bootloader (no recovery, sideload, fastboot, edl), never adb
# push, install, sideload, root, remount or shell. Nothing is written.
#
# Kernel command line keys that refuse the image (as key or key=value):
REFUSE_CMDLINE=(androidboot.doha.timeout androidboot.slot_suffix doha.chgon
	debug.doha.return androidboot.force_normal_boot skip_initramfs)
# Ramdisk paths (python regex) that mean an Android or storage-using ramdisk:
REFUSE_NAMES='(^|/)fstab|\.rc$|doha_return|doha_timeout|(^|/)first_stage_ramdisk(/|$)|^(system|vendor|sbin|product|odm)(/|$)|(^|/)(adbd|e2fsck|mke2fs|make_f2fs|mkfs[^/]*|sgdisk|blkdiscard|dd|rmtfs|tqftpserv|hexagonrpcd|ssc-list|ssc-stream)$'
# Byte strings that refuse any ELF or script in the ramdisk (block devices,
# storage, the wipe scripts):
REFUSE_STRINGS=(userdata /dev/block /dev/mmcblk mmcblk0 /dev/sd /dev/nvme BLKDISCARD
	make_f2fs mke2fs doha_return doha_timeout androidboot.doha.timeout modemst
	by-name /data/)
# Regex for the selftest: none of this may appear outside this block.
FORBIDDEN_RE='\b(flash|flashing|erase|format|set_active|oem|update|sideload|wipe|doha_return|doha_timeout|mkfs|blkdiscard|remount|push|install)\b|androidboot\.doha\.timeout|reboot +(recovery|fastboot|sideload|edl)|(^|[[:space:]])-w([[:space:]]|$)|\bdd +if=|\badb\b[^#]*\b(shell|root)\b'
# ---- END REFUSAL LIST --------------------------------------------------------

# /bin programs the image may carry (build.sh's base set; the modem and
# sensor daemons are refused: the plan builds with FW_MODEM=0 FW_DSP=0).
BIN_ALLOWED=(qrtr-lookup tinymix tinyplay tinycap tinypcminfo)
# Images that are safe but useless for this test:
USELESS_CMDLINE=(msm.modeset=0)
MAX_IMAGE=$((64 * 1024 * 1024))

HC_ACM_DEV=${HC_ACM_DEV:-/dev/ttyACM0}
HC_CAPTURE=${HC_CAPTURE:-$HERE/../acm-capture.sh}
HC_CAPTURE_SECS=${HC_CAPTURE_SECS:-300}
HC_FB_WAIT=${HC_FB_WAIT:-180}       # s for the phone to show up in fastboot
HC_ACM_WAIT=${HC_ACM_WAIT:-150}     # s from fastboot boot to the first log line
HC_LOG_WAIT=${HC_LOG_WAIT:-90}      # s for each kernel line after the log starts
HC_TOUCH_WAIT=${HC_TOUCH_WAIT:-60}  # s for the owner's first touch
HC_ASK_WAIT=${HC_ASK_WAIT:-120}     # s for an answer from the owner
HC_POLL=${HC_POLL:-1}

say() { printf '%s\n' "$*" >&2; }
# ask prompt: one line from stdin (the owner), empty on timeout.
ask() { local a=; say ">>> $1"; read -r -t "$HC_ASK_WAIT" a || a=; printf '%s' "$a"; }

# ---- wrappers: the only routes to the phone --------------------------------
fb() {
	case $1 in
	devices) timeout 20 fastboot devices < /dev/null 2>&1 ;;
	getvar) [ $# = 2 ] || { say "fb: refused: $*"; return 99; }
		timeout 20 fastboot -s "$HIMAX_SERIAL" getvar "$2" < /dev/null 2>&1 ;;
	boot) [ $# = 2 ] && [ "$2" = "$IMG" ] || { say "fb: refused: $*"; return 99; }
		timeout 120 fastboot -s "$HIMAX_SERIAL" boot "$2" < /dev/null 2>&1 ;;
	*) say "fb: refused: $*"; return 99 ;;
	esac
}
ab() {
	case "$*" in
	devices) timeout 20 adb devices < /dev/null 2>&1 | tr -d '\r' ;;
	"reboot bootloader") timeout 30 adb -s "$HIMAX_SERIAL" reboot bootloader < /dev/null 2>&1 ;;
	*) say "ab: refused: $*"; return 99 ;;
	esac
}
in_fastboot() { fb devices | awk -v s="$HIMAX_SERIAL" '$1 == s && $2 == "fastboot" { f = 1 } END { exit !f }'; }
in_adb() { ab devices | awk -v s="$HIMAX_SERIAL" '$1 == s && $2 == "device" { f = 1 } END { exit !f }'; }
# getvar NAME: the value fastboot printed ("NAME: value" on stderr).
getvar() { fb getvar "$1" | sed -n "s/^$1: *//p" | head -1 | tr -d '\r'; }

# ---- image inspection (no phone) -------------------------------------------
# inspect_image IMG: prints "cmdline: ..." and the reasons; returns 0 only if
# the image is an initramfs-only test image that cannot touch storage.
inspect_image() {
	local bad_names bad_strings bins useless
	bad_strings=$(printf '%s\n' "${REFUSE_STRINGS[@]}")
	bins=$(printf '%s\n' "${BIN_ALLOWED[@]}")
	useless=$(printf '%s\n' "${USELESS_CMDLINE[@]}")
	bad_names=$REFUSE_NAMES
	HC_BAD_CMDLINE=$(printf '%s\n' "${REFUSE_CMDLINE[@]}") HC_BAD_NAMES=$bad_names \
	HC_BAD_STRINGS=$bad_strings HC_BINS=$bins HC_USELESS=$useless HC_MAX=$MAX_IMAGE \
		python3 -I - "$1" <<'PY'
import gzip, lzma, os, re, struct, sys
path = sys.argv[1]
env = os.environ
bad_cmd = [x for x in env["HC_BAD_CMDLINE"].split("\n") if x]
bad_names = re.compile(env["HC_BAD_NAMES"])
bad_strings = [x.encode() for x in env["HC_BAD_STRINGS"].split("\n") if x]
bins = set(x for x in env["HC_BINS"].split("\n") if x)
useless = [x for x in env["HC_USELESS"].split("\n") if x]
why = []
def out(*a): print(*a)
def done():
    for w in why:
        out("REFUSE: " + w)
    if not why:
        out("image OK: initramfs-only, no storage access found")
    sys.exit(1 if why else 0)
size = os.path.getsize(path)
if size > int(env["HC_MAX"]):
    why.append(f"image is {size} bytes, over 64 MiB: not the small initramfs-only image")
with open(path, "rb") as f:
    data = f.read(min(size, int(env["HC_MAX"]) + 1))
if data[:8] != b"ANDROID!":
    why.append("no ANDROID! boot image magic"); done()
hv = struct.unpack_from("<I", data, 40)[0]
if hv != 2:
    why.append(f"boot header version {hv}: mainline/build.sh writes v2 only (v3/v4 is an Android product or GKI layout)")
    done()
ks, _, rs, _, ss, _, _, page = struct.unpack_from("<8I", data, 8)
cmdline = (data[64:64 + 512].split(b"\0")[0] + data[608:608 + 1024].split(b"\0")[0]).decode("ascii", "replace")
out("cmdline: " + cmdline)
toks = cmdline.split()
keys = [t.split("=", 1)[0] for t in toks]
for k in bad_cmd:
    if k in keys:
        why.append(f"kernel command line has {k}")
    elif k in cmdline:
        why.append(f"kernel command line mentions {k}")
for u in useless:
    if u in toks:
        why.append(f"{u} on the command line: the panel driver would not run (the -fb image?); use the plain image")
if "rdinit=/init" not in toks:
    why.append("no rdinit=/init on the command line: not the initramfs-only test image")
pv = [t.split("=", 1)[1] for t in toks if t.startswith("doha.panel=")]
out("doha.panel: " + (pv[-1] if pv else "-"))
if page not in (2048, 4096) or rs == 0:
    why.append(f"odd page size {page} or no ramdisk ({rs} bytes)"); done()
def pages(n): return (n + page - 1) // page
roff = page * (1 + pages(ks))
rd = data[roff:roff + rs]
if len(rd) != rs:
    why.append("ramdisk is cut short"); done()
try:
    if rd[:6] == b"\xfd7zXZ\x00":
        cp = lzma.decompress(rd)
    elif rd[:2] == b"\x1f\x8b":
        cp = gzip.decompress(rd)
    elif rd[:6] == b"070701":
        cp = rd
    else:
        why.append(f"ramdisk compression {rd[:4].hex()} not readable here (xz, gzip or plain cpio): cannot inspect it"); done()
except Exception as e:
    why.append(f"ramdisk does not decompress: {e}"); done()
files = {}
i = 0
while i + 110 <= len(cp):
    if cp[i:i + 6] != b"070701":
        if cp[i:i + 1] == b"\0":
            i += 1; continue
        why.append(f"ramdisk is not a newc cpio at byte {i}"); done()
    h = [int(cp[i + 6 + 8 * j:i + 14 + 8 * j], 16) for j in range(13)]
    mode, fsize, nsize = h[1], h[6], h[11]
    n0 = i + 110
    name = cp[n0:n0 + nsize - 1].decode("utf-8", "replace")
    d0 = (n0 + nsize + 3) & ~3
    body = cp[d0:d0 + fsize]
    i = (d0 + fsize + 3) & ~3
    if name == "TRAILER!!!":
        continue
    name = re.sub(r"^(\./|/)+", "", name)
    files[name] = (mode, body)
out(f"ramdisk: {len(files)} entries")
if "init" not in files:
    why.append("ramdisk has no /init")
else:
    m, b = files["init"]
    if m & 0o170000 != 0o100000:
        why.append("/init is not a regular file (an Android ramdisk links it to system/bin/init)")
    elif b[:4] != b"\x7fELF":
        why.append("/init is not an ELF program")
for name, (m, b) in sorted(files.items()):
    if bad_names.search(name):
        why.append(f"ramdisk has {name}")
    if name.startswith("bin/") and m & 0o170000 == 0o100000 and name[4:] not in bins:
        why.append(f"ramdisk has /{name}, not in the allowed /bin set ({' '.join(sorted(bins))})")
    if m & 0o170000 == 0o100000 and (b[:4] == b"\x7fELF" or b[:2] == b"#!"):
        for s in bad_strings:
            if s in b:
                why.append(f"/{name} contains '{s.decode()}'")
if not any(re.search(r"(^|/)ds_Himax_firmware\.bin$", n) for n in files):
    why.append("no ds_Himax_firmware.bin in the ramdisk: the touch test would fail anyway (build with firmware)")
done()
PY
}

# ---- log helpers ------------------------------------------------------------
# wait_log ERE secs: 0 once the capture has a matching line, 1 on timeout.
wait_log() {
	local dl=$(( $(date +%s) + $2 ))
	while :; do
		grep -a -q -E "$1" "$ACM" 2> /dev/null && return 0
		[ "$(date +%s)" -ge "$dl" ] && return 1
		kill -0 "$CAP_PID" 2> /dev/null || { grep -a -q -E "$1" "$ACM" 2> /dev/null; return; }
		sleep "$HC_POLL"
	done
}
logl() { grep -a -E "$1" "$ACM" 2> /dev/null | head -"${2:-1}" | cut -c1-300; }

abort_help() {
	say ""
	say "To give the phone back: if it shows the fastboot screen, press Power on START"
	say "(or run: fastboot -s $HIMAX_SERIAL reboot). If the kernel runs, the init restarts"
	say "it into its own OS about 3 minutes after the boot. If it is still dark after 4"
	say "minutes, hold Power 10-15 s, then power it on normally. Nothing was written."
}

# ---- run ----------------------------------------------------------------------
hc_run() {
	local run= ok=0 insp panel_ov fbo slot unl prod a src line x y n
	while [ $# -gt 0 ]; do
		case $1 in
		--i-have-the-owners-ok) ok=1 ;;
		--run) run=${2:-}; shift ;;
		-*) say "unknown option $1"; return 2 ;;
		*) IMG=$1 ;;
		esac
		shift
	done
	if [ "$ok" != 1 ]; then
		say "refusing: pass --i-have-the-owners-ok, and only after the owner lent the phone for this test"; return 2
	fi
	if [ "${DOHA_SERIAL:-}" != "$HIMAX_SERIAL" ]; then
		say "refusing serial '${DOHA_SERIAL:-unset}': this script is only for the borrowed daily-use phone; set DOHA_SERIAL=$HIMAX_SERIAL explicitly"; return 2
	fi
	if [ -n "${ANDROID_SERIAL:-}" ] && [ "$ANDROID_SERIAL" != "$HIMAX_SERIAL" ]; then
		say "refusing: ANDROID_SERIAL=$ANDROID_SERIAL disagrees with DOHA_SERIAL"; return 2
	fi
	[ -n "${IMG:-}" ] && [ -f "$IMG" ] || { say "refusing: no image file given (${IMG:-none})"; return 2; }
	IMG=$(readlink -f "$IMG")
	say "== inspecting $IMG (no phone call yet)"
	if ! insp=$(inspect_image "$IMG"); then
		printf '%s\n' "$insp" >&2
		say "refusing the image: build it as in docs/mainline/HIMAX-TEST-PLAN.md, 'Before the loan'"; return 3
	fi
	printf '%s\n' "$insp" >&2
	panel_ov=$(printf '%s\n' "$insp" | sed -n 's/^doha\.panel: //p')
	[ -n "$run" ] || run=himax-check-$(date +%Y%m%d-%H%M%S)
	RUNDIR=$(doha_logdir "$run") || return 2
	printf '%s\n' "$insp" > "$RUNDIR/image.txt"
	doha_rec_open "$run" -f || return 2
	ACM=$RUNDIR/acm.txt

	say "== finding the phone (serial $HIMAX_SERIAL)"
	if ! in_fastboot; then
		if in_adb; then
			a=$(ask "The phone runs its own OS with adb authorised. Restart it into fastboot with 'adb reboot bootloader'? [y/N]")
			if [ "$a" = y ]; then ab reboot bootloader > /dev/null
			else say "Then the owner powers it off and holds Vol-down + Power until the fastboot screen."; fi
		else
			say "Owner: power the phone off, then hold Vol-down + Power until the fastboot screen; USB to this host."
		fi
		n=$(( $(date +%s) + HC_FB_WAIT ))
		until in_fastboot; do
			[ "$(date +%s)" -ge "$n" ] && { say "refusing: $HIMAX_SERIAL not in fastboot after $HC_FB_WAIT s"; abort_help; return 4; }
			sleep "$HC_POLL"
		done
	fi
	# Motorola's loader has no "unlocked" variable; it says securestate:
	# flashing_unlocked (checked on the test unit, 2026-12-27)
	unl=$(getvar unlocked)
	[ -n "$unl" ] || case $(getvar securestate) in flashing_unlocked) unl=yes ;; esac
	slot=$(getvar current-slot); prod=$(getvar product)
	say "unlocked: ${unl:-?}  current-slot: ${slot:-?}  product: ${prod:-?}"
	printf 'unlocked=%s current-slot=%s product=%s\n' "$unl" "$slot" "$prod" > "$RUNDIR/fastboot.txt"
	if [ "$unl" != yes ]; then
		say "refusing: boot loader not unlocked ('$unl'): fastboot boot would be refused; nothing was run"; abort_help; return 4
	fi
	if [ -e "$HC_ACM_DEV" ]; then
		say "refusing: $HC_ACM_DEV exists already (another device?): unplug it so the capture reads this phone"; abort_help; return 4
	fi
	a=$(ask "Next: fastboot boot $(basename "$IMG") from RAM (about 4 minutes, it restarts into its own OS by itself, nothing is written). Type boot to go on")
	[ "$a" = boot ] || { say "not booted (answer '$a')"; abort_help; return 4; }

	"$HC_CAPTURE" "$ACM" "$HC_CAPTURE_SECS" 2> "$RUNDIR/capture.err" &
	CAP_PID=$!
	fbo=$(fb boot "$IMG"); printf '%s\n' "$fbo" > "$RUNDIR/fastboot-boot.txt"
	if ! printf '%s\n' "$fbo" | grep -q 'Booting.*OKAY\|^OKAY\|Finished'; then
		printf '%s\n' "$fbo" | tail -3 >&2
		say "boot not accepted: do not retry with other options"; kill "$CAP_PID" 2> /dev/null; abort_help; return 4
	fi
	say "== booted from RAM; reading the kernel log over $HC_ACM_DEV"

	# acm_log
	if wait_log '.' "$HC_ACM_WAIT" && wait_log 'Linux version|doha5:|init: report in' "$HC_LOG_WAIT"; then
		doha_rec acm_log PASS "capture running, $(wc -l < "$ACM") lines so far"
	else
		doha_rec acm_log FAIL "no kernel log over ACM ($(head -c 200 "$ACM" 2> /dev/null; cat "$RUNDIR/capture.err" 2> /dev/null | tail -1))"
		a=$(ask "No log. Does the phone screen show anything (text, logo)? [y/n]")
		doha_rec panel_visible "$([ "$a" = y ] && echo PASS || echo FAIL)" "owner answered '$a' with no ACM log; read pstore from its own OS later"
		abort_help; wait "$CAP_PID" 2> /dev/null
		return 1
	fi

	# variant and selector
	if wait_log 'doha-variant: .*(panel and touchscreen, from|unknown panel|could not be changed)' "$HC_LOG_WAIT"; then
		line=$(logl 'doha-variant: .*(panel and touchscreen, from|unknown panel|could not be changed)')
		if printf '%s' "$line" | grep -q 'DS HX83112A panel and touchscreen, from'; then
			doha_rec variant PASS "$line"
		else
			if [ "$panel_ov" = - ]; then doha_rec variant FAIL "$line (next: the image with doha.panel=ds, himax-237b)"
			else doha_rec variant FAIL "$line"; fi
		fi
		src=$(printf '%s' "$line" | sed -n 's/.*, from \(.*\)$/\1/p')
		if [ "$panel_ov" != - ]; then
			if printf '%s' "$src" | grep -q "^doha.panel \"$panel_ov\""; then doha_rec panel_selector PASS "from $src (image has doha.panel=$panel_ov)"
			else doha_rec panel_selector FAIL "image has doha.panel=$panel_ov, the selector said '${src:-nothing}'"; fi
		elif [ -n "$src" ]; then
			doha_rec panel_selector PASS "from $src (no override: the boot loader's answer works)"
		else
			doha_rec panel_selector FAIL "no source in '$line': the boot loader gives neither mmi,panel_name nor msm_drm.dsi_display0"
		fi
		line=$(logl 'doha-variant: .*(ignoring doha.panel|boot loader disagrees|overrides the boot loader)' 3)
		[ -n "$line" ] && printf 'selector notes: %s\n' "$line" >> "$DOHA_TXT"
		line=$(logl 'chosen mmi,panel_name:|msm_drm.dsi_display0=' 2)
		[ -n "$line" ] && printf 'boot loader inputs: %s\n' "$line" >> "$DOHA_TXT"
	else
		doha_rec variant FAIL "no doha-variant line in $HC_LOG_WAIT s"
		doha_rec panel_selector SKIP "no doha-variant line"
	fi

	# panel
	wait_log 'msm-kmsdrmfb frame buffer device|Failed to initialize panel|Panel not on after init' "$HC_LOG_WAIT"
	sleep "$HC_POLL"
	line=$(logl 'Failed to initialize panel|Panel not on after init|Failed to read power mode' 3)
	if [ -n "$line" ]; then doha_rec panel_probe FAIL "$line"
	elif [ -n "$(logl 'msm-kmsdrmfb frame buffer device')" ]; then doha_rec panel_probe PASS "$(logl 'msm-kmsdrmfb frame buffer device')"
	else doha_rec panel_probe FAIL "no msm-kmsdrmfb line in $HC_LOG_WAIT s (DSI or panel did not bind)"; fi
	a=$(ask "Owner: does the phone screen show lines of text now (the test console)? [y/n]")
	case $a in
	y) doha_rec panel_visible PASS "owner sees the console" ;;
	n) doha_rec panel_visible FAIL "owner: screen dark or garbled (suspects: PHY timings, HIMAX-TEST-PLAN 'Differences' 1)" ;;
	*) doha_rec panel_visible SKIP "no answer" ;;
	esac

	# touch probe
	wait_log 'Himax HX83112A Touchscreen|no HX83112A found|doha6: touch: no touchscreen' "$HC_LOG_WAIT"
	line=$(logl 'no HX83112A found|hx83112a.*(failed to enable supplies|no interrupt|probe.*failed)' 2)
	if [ -n "$line" ]; then doha_rec touch_probe FAIL "$line"
	elif [ -n "$(logl 'FocalTech FT8719 Touchscreen')" ]; then doha_rec touch_probe FAIL "the FocalTech node was bound: $(logl 'FocalTech FT8719 Touchscreen')"
	elif [ -n "$(logl 'Himax HX83112A Touchscreen')" ]; then doha_rec touch_probe PASS "$(logl 'Himax HX83112A Touchscreen')"
	else doha_rec touch_probe FAIL "no Himax HX83112A Touchscreen input device"; fi

	# touch event
	say ">>> Owner: tap, hold and swipe on the screen for about 10 s now (waiting $HC_TOUCH_WAIT s)"
	if wait_log 'doha6: touch down x=|doha6: touch: no touchscreen' "$HC_TOUCH_WAIT" &&
		line=$(logl 'doha6: touch down x=') && [ -n "$line" ]; then
		x=$(printf '%s' "$line" | sed -n 's/.*x=\(-\?[0-9]*\).*/\1/p'); y=$(printf '%s' "$line" | sed -n 's/.*y=\(-\?[0-9]*\).*/\1/p')
		n=$(grep -a -c 'doha6: touch down x=' "$ACM")
		if [ "${x:--1}" -ge 0 ] && [ "$x" -le 1079 ] && [ "${y:--1}" -ge 0 ] && [ "$y" -le 2279 ]; then
			doha_rec touch_event PASS "first touch x=$x y=$y, $n down events so far"
		else
			doha_rec touch_event FAIL "first touch x=$x y=$y is outside 0..1079 / 0..2279"
		fi
	else
		doha_rec touch_event FAIL "no touch event in $HC_TOUCH_WAIT s $(logl 'doha6: touch:')"
	fi

	# firmware (errors can come at panel prepare, i.e. after the probe)
	line=$(logl '(Direct firmware load for|failed to load) [^ ]*[Hh]imax|code CRC check failed|config CRC check failed|firmware download failed' 3)
	if [ -n "$line" ]; then doha_rec touch_firmware FAIL "$line"
	elif [ -n "$(logl 'hx83112a.*(firmware 0x|IC ID)')" ]; then doha_rec touch_firmware PASS "$(logl 'hx83112a.*(firmware 0x|IC ID)')"
	elif grep -q '^PASS touch_event' "$DOHA_TXT"; then doha_rec touch_firmware PASS "no firmware error; touch events prove it loaded (success lines are dev_dbg)"
	else doha_rec touch_firmware FAIL "no firmware error line, but no touch event either"; fi
	[ -n "$(logl 'controller stopped reporting, reloading')" ] && printf 'note: %s\n' "$(logl 'controller stopped reporting, reloading' 3)" >> "$DOHA_TXT"

	say "== checks done; the init restarts the phone into its own OS about 3 minutes after the boot. Waiting for the capture to end."
	wait "$CAP_PID" 2> /dev/null
	if grep -a -q 'init: rebooting' "$ACM"; then doha_rec returned PASS "init: rebooting seen"
	else doha_rec returned SKIP "no 'init: rebooting' in the capture (it may end first)"; fi
	say ""
	say "Owner: the phone should now boot its own OS. If it does not within 4 minutes"
	say "of the boot, hold Power 10-15 s and power it on normally (or, on the fastboot"
	say "screen, press Power on START / fastboot -s $HIMAX_SERIAL reboot). Unlock it once to"
	say "check it is as before. Nothing was written to it."
	say "results: $DOHA_TXT"
	[ "$DOHA_REC_FAIL" = 0 ]
}

# Sourced (the selftest does, to call fb/ab/inspect_image): define only.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
case ${1:-} in
selftest) exec bash "$HERE/tests/himax-check-selftest.sh" ;;
--inspect) [ -f "${2:-}" ] || { say "usage: $0 --inspect IMAGE"; exit 2; }; inspect_image "$2"; exit $? ;;
"") sed -n '2,/^set -u/p' "$0" | sed '$d'; exit 2 ;;
*) hc_run "$@"; exit $? ;;
esac
