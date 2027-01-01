#!/bin/bash
# Unattended test boot of the mainline Android product on the test unit
# (M1 #170, docs/mainline/ANDROID-USERSPACE.md section 13).
#
# Usage: mainline/android/test-boot.sh run <imagedir> <runname> [super] [--attended]
#        mainline/android/test-boot.sh watch <runname> [minutes]
#        mainline/android/test-boot.sh input <runname>
#        mainline/android/test-boot.sh gpu <runname>
#        mainline/android/test-boot.sh bt <runname>
#        mainline/android/test-boot.sh modem <runname>
#        mainline/android/test-boot.sh wifi <runname> [cycles]
#        mainline/android/test-boot.sh audio <runname>
#        mainline/android/test-boot.sh audioinit <runname>
#        mainline/android/test-boot.sh check <runname> [-f]   (-f: overwrite a run)
#        mainline/android/test-boot.sh compare <runname-a> <runname-b> [-v]
#        mainline/android/test-boot.sh restart <imagedir> [--attended]
#        mainline/android/test-boot.sh boot-fresh <imagedir> [--attended]
#        mainline/android/test-boot.sh back
#        mainline/android/test-boot.sh return <runname>   (host attached: end a mainline run)
#        mainline/android/test-boot.sh selftest      (fake adb/fastboot, no phone)
#
# Before the phone is touched, run, restart and boot-fresh check that every
# image file exists and is readable, and that boot.img's command line has
# androidboot.slot_suffix=_b (and no other slot_suffix) and the bring-up
# timer androidboot.doha.timeout=<s> (#212); without the timer they refuse
# unless --attended is given (the owner watches the phone). Run names must
# match [A-Za-z0-9._-]+. Once userdata is erased, any failure or INT/TERM/HUP
# prints "PHONE WIPED" and the recovery step (test-boot.sh back).
# Exit status of run: 0 mainline up and mobile data off; 1 a failure (or
# mobile data on); 5 mainline didn't come up and LineageOS did (pstore saved).
#
# run:  from LineageOS (adb) or fastboot: erase userdata, with "super"
#       flash super_system.img/super_vendor.img to system_b/vendor_b,
#       then `fastboot boot` <imagedir>/boot.img (its command line must
#       carry androidboot.slot_suffix=_b; the active slot stays A, so a
#       plain reset lands in LineageOS. Since #176 the kernel honours
#       reboot modes: a reboot with reason "bootloader" ends in fastboot
#       (ramoops cleared) and "recovery" in LineageOS recovery; init's own
#       fatal reboots are kept plain by the product's command line).
#       Waits for adb: if the mainline product
#       answers, saves uname/getprop/dmesg/logcat to
#       ~/doha/mainline/logs/<runname>/ and leaves it running (the
#       bring-up timer reboots it later); otherwise it collects pstore
#       from whatever came up (LineageOS) into the same folder.
# boot-fresh: `fastboot erase userdata`, then `fastboot boot` of
#       <imagedir>/boot.img, from LineageOS (adb) or fastboot, no flashing
#       of super (slot B's super must already hold the matching image). Use it for the first mainline boot after a return to
#       LineageOS (doha_return.sh or `back`): LineageOS has then set its own
#       /data encryption policy, and a mainline boot on that /data lands in
#       recovery. `restart` keeps /data (in-run restarts only) and so must
#       not be used for that first boot; a plain `fastboot boot boot.img`
#       needs the same `fastboot erase userdata` first.
# watch: on the running mainline product (after run), try `adb root`,
#       sample the pids of system_server, zygote64 and surfaceflinger
#       every 30 s for <minutes> (default 6) into pids.txt, then save
#       getprop, ps, dmesg, logcat (all buffers) and the crash buffer to
#       ~/doha/mainline/logs/<runname>/ (M2 #172: "system_server keeps its
#       pid for 5+ minutes").
# input: on the running mainline product (M4 #176), save the input state
#       to ~/doha/mainline/logs/<runname>/input.txt: /proc/bus/input/devices,
#       `getevent -p`, the touch/pwrkey kernel lines, `dumpsys input`
#       devices; then blank and unblank the panel twice (KEYCODE_SLEEP /
#       KEYCODE_WAKEUP, i.e. panel unprepare/prepare, touch stop/start)
#       and save the kernel lines again. Proves the firmware loads and the
#       controller restarts; only a finger proves events (owner check in
#       docs/mainline/ANDROID-USERSPACE.md section 15).
# gpu:  on the running mainline product (M5 #180), save the GPU state to
#       ~/doha/mainline/logs/<runname>/gpu.txt: SurfaceFlinger's GLES
#       line, the EGL/Vulkan properties, the GPU firmware in /vendor, the
#       GPU devfreq state, then some UI work (Settings, a few swipes, the
#       notification shade) and HWUI's pipeline and frame stats for
#       Settings and SystemUI, turnip's `cmd gpu vkjson` summary, and the
#       kernel's GPU lines (faults, hangs, recoveries show there) and
#       Mesa's log lines.
# bt:   on the running mainline product (M7a #182), save the Bluetooth
#       state to ~/doha/mainline/logs/<runname>/bt.txt: doha_btaddr's and
#       the HAL's log lines, kernel Bluetooth lines, crashes of
#       com.android.bluetooth; then, with an HCI snoop log on, turn
#       Bluetooth off and on (cmd bluetooth_manager), check the adapter
#       address against ro.boot.btmacaddr (prints only whether it matches),
#       open Settings' "pair new device" page for 40 s (it runs discovery)
#       and count the devices in the snoop log (btsnoop-count.py: counts
#       only; the log is deleted, it holds other people's addresses), then
#       another off/on cycle.
# modem: on the running mainline product (M7b #184), save the modem state
#       to ~/doha/mainline/logs/<runname>/modem.txt: the services
#       (tqftpserv, doha-rmtfs-prep, rmtfs) and rmtfs' arguments, the
#       kernel's read-only flag of each EFS partition, the remoteprocs,
#       what rmtfs and tqftpserv served (logcat: opens and allocations in
#       full, I/O lines counted), the QRTR services (qrtr-lookup), wlan0
#       and ath10k's kernel lines, the network interfaces with an
#       address (no mobile data, CLAUDE.md), and whether the EFS
#       partitions' contents changed over a minute (hashes compared on
#       the phone, not printed: they're the phone's IMEI and calibration).
#       Run it right after `run`: logcat's 256 KiB main buffer drops the
#       boot's rmtfs and tqftpserv lines after 2-3 minutes (`run` saves
#       the whole logcat at adb time, logcat.txt, as a fallback).
# wifi: on the running mainline product (M7c #186), run wifi-check.sh on
#       the phone and save its output to ~/doha/mainline/logs/<runname>/wifi.txt:
#       the Wi-Fi services, features, regulatory domain, then (off first if
#       LineageOS's default turned Wi-Fi on at boot) `cmd wifi
#       set-wifi-enabled enabled` with its timing, selected `dumpsys wifi`
#       lines, MAC verdicts (factory/current vs the phone's addresses,
#       compared on the phone), a scan through the framework reduced to
#       counts per band, a check that no scanned BSSID or SSID shows up in
#       logcat or dmesg, <cycles> (default 2) off/on cycles with a scan
#       each, and crash/restart counts. Never prints an SSID, a BSSID or
#       the phone's MAC; configures no network.
# audio: on the running mainline product (M8a #189), run audio-check.sh
#       on the phone (output in ~/doha/mainline/logs/<runname>/audio.txt):
#       sound card and mixer state, a quiet tone through the framework
#       (doha_audiotest, AAudio) with AudioFlinger's threads, the PCM's
#       hw_params, DAPM and the speaker amp's registers while it plays,
#       the amp's IMON/VMON loopback of that tone (tinycap on
#       MultiMedia1), a framework recording with the loopback on the
#       capture route and one from the built-in mic route, and
#       audioserver/HAL restarts. Pulls the WAV files and analyses them
#       with audio-level.py (audio-levels.txt). Sets the music volume to
#       its maximum; the speaker gain stays capped by doha-audio-init.
# audioinit: on the running mainline product (#194), run
#       audio-init-check.sh on the phone (output in
#       ~/doha/mainline/logs/<runname>/audio-init.txt): doha-audio-init's
#       order (gain cap set and verified before the speaker route), a
#       forced cap-write failure leaving the route off, and the mixer
#       set again after an ADSP stop/start. Opens no PCM, plays nothing.
# check: regression check of the running mainline product (#362): one
#       PASS/FAIL/SKIP line per item (boot, system_server, dmesg, display,
#       touch, GLES, Wi-Fi, Bluetooth toggle, modem, audio card, sensors,
#       cameras, SELinux) into ~/doha/mainline/logs/<runname>/check.txt and
#       check.tsv; exit status 1 on any FAIL. Read-only: no reboot, input,
#       sound, mobile data or RTC alarm. Implemented in check.sh.
# compare: items whose result differs between two runs' check.tsv.
# back: reboot to fastboot, erase userdata (LineageOS can't use the
#       mainline product's /data) and boot LineageOS on slot A. Then
#       follow CLAUDE.md's mobile-data steps after a wipe.
#
# Only for the test unit <test-unit>: erasing userdata needs no
# confirmation there (CLAUDE.md). /metadata can't be erased from fastboot
# on this bootloader and is left as it is.
set -u
S=${S:-${DOHA_SERIAL:-${ANDROID_SERIAL:-TESTUNIT01}}}
HERE=$(cd "$(dirname "$0")" && pwd)
LOGS=${LOGS:-$HOME/doha/mainline/logs}
# Shared guard and data check (doha_android#87): lib/doha-test.sh.
. "$HERE/lib/doha-test.sh"

# Once userdata is being erased (or doha_return.sh, which wipes, has started)
# WIPED holds what happened, and every exit that isn't a clean finish (die,
# INT/TERM/HUP) says the phone is wiped and how to get it back (#232).
WIPED=
WIPE_MAYBE=
wiped_note() {
	[ -n "$WIPED" ] || return 0
	cat >&2 <<EOF
test-boot.sh: PHONE WIPED ($WIPED): /data ${WIPE_MAYBE:-is erased} and the phone is in
  fastboot or in a half-booted image, not in a usable LineageOS.
  Recover with: mainline/android/test-boot.sh back
  (if it already sits in fastboot, also: fastboot -s $S reboot)
  then the CLAUDE.md mobile-data steps after a wipe.
EOF
}
die() { echo "test-boot.sh: $*" >&2; wiped_note; exit 1; }
on_sig() { echo "test-boot.sh: interrupted ($1)" >&2; [ -z "$WAITPID" ] || kill "$WAITPID" 2> /dev/null; wiped_note; exit "$2"; }
# bgwait <seconds> <bash code>: `timeout N bash -c CODE` as a background job
# plus `wait`, because bash holds a trapped signal until a foreground job ends
# and timeout sits in its own process group (a Ctrl-C or kill during a 900 s
# wait was ignored that long, #232). Same exit code (124 on timeout) and
# output. Before the first erase no trap is set yet: set one for the wait, so
# the wait job isn't left behind.
WAITPID=
bgwait() {
	local rc own=
	[ -n "$WIPED" ] || { own=1; trap 'on_sig INT 130' INT; trap 'on_sig TERM 143' TERM; trap 'on_sig HUP 129' HUP; }
	timeout "$1" bash -c "$2" &
	WAITPID=$!
	wait $WAITPID; rc=$?
	WAITPID=
	[ -z "$own" ] || trap - INT TERM HUP
	return $rc
}
# mark_wiped: the erase is under way or done. mark_maybe_wiped: doha_return.sh was
# started on the phone, which may have wiped /data or not yet; the notes then say
# "may be wiped" until the phone shows up in fastboot (wipe done, then reboot).
mark_maybe_wiped() { mark_wiped "$1"; WIPE_MAYBE='may be wiped (doha_return.sh started, not yet confirmed)'; }
mark_wiped() { WIPE_MAYBE=; WIPED=$1; trap 'on_sig INT 130' INT; trap 'on_sig TERM 143' TERM; trap 'on_sig HUP 129' HUP; }
unmark_wiped() { WIPED=; trap - INT TERM HUP; }
# Run names go into a root shell command on the phone (return) and into rm
# paths (audio): letters, digits, dot, underscore, dash only; not . or ..
valid_run() {
	[[ ${1:-} =~ ^[A-Za-z0-9._-]+$ ]] && [ "$1" != . ] && [ "$1" != .. ] ||
		die "bad run name '${1:-}': only [A-Za-z0-9._-]+, not . or .."
}
cur_slot() { fastboot -s $S getvar current-slot 2>&1 | tr -d '\r' | awk '/current-slot/{print $2}'; }
slot_a() { [ "$(cur_slot)" = a ] || die "active slot is not A: LineageOS must stay the active slot"; }
# img_check <boot.img> <attended 0|1>: before any adb or fastboot call. The
# command line is in the first 2048 bytes of a v0-v4 boot image header;
# split into words (any blank or non-printable byte ends one) so options match
# whole. Needs androidboot.slot_suffix=_b and no other slot_suffix, and the
# bring-up timer androidboot.doha.timeout=<s> (#212: an unattended boot
# without it never returns to LineageOS) unless --attended was given.
img_check() {
	local f=$1 att=${2:-0} w
	[ -f "$f" ] && [ -r "$f" ] || die "no readable boot.img: $f"
	w=$(head -c 2048 "$f" | tr -c '[:graph:]' '\n' | grep -a '^androidboot\.')
	grep -qx 'androidboot\.slot_suffix=_b' <<< "$w" ||
		die "$f has no androidboot.slot_suffix=_b in its command line"
	if grep '^androidboot\.slot_suffix=' <<< "$w" | grep -qvx 'androidboot\.slot_suffix=_b'; then
		die "$f has another androidboot.slot_suffix besides _b in its command line"
	fi
	if ! grep -q '^androidboot\.doha\.timeout=.' <<< "$w"; then
		[ "$att" = 1 ] || die "$f has no androidboot.doha.timeout=<s> (bring-up timer) in its command line; every unattended boot needs it (#212). Only with the owner watching: --attended"
		echo "test-boot.sh: --attended: $f has no bring-up timer; the owner must watch the phone" >&2
	fi
}
state() { adb devices | tr -d '\r' | awk -v s=$S '$1==s{print $2}'; }
# data_verdict: after a boot, the lib's mobile-data check (dumpsys
# connectivity plus IPv4 and IPv6 non-link-local rmnet_data* addresses) as
# PASS/FAIL/UNKNOWN. Returns 1 (FAIL) on data on, or UNKNOWN, when a SIM is
# present (gsm.sim.state not ABSENT; a missing property counts as present).
# Data goes off first (CLAUDE.md), then it is checked.
data_verdict() {
	local rc sim
	adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	DOHA_S=$S; doha_data_check; rc=$?
	sim=$(adb -s $S shell getprop gsm.sim.state 2> /dev/null | tr -d '\r')
	case $rc in
	0) echo "PASS mobile data off"; return 0 ;;
	1) echo "FAIL mobile data is ON"; [ "$sim" = ABSENT ] && { echo "(no SIM: not failing the run)"; return 0; }; return 1 ;;
	*) echo "UNKNOWN mobile data state"; [ "$sim" = ABSENT ] && { echo "(no SIM: not failing the run)"; return 0; }; return 1 ;;
	esac
}
is_mainline() { [ "$(adb -s $S shell getprop ro.product.device 2>/dev/null | tr -d '\r')" = amogus_doha_mainline ]; }
# Test helper only, never in a shipped image (#229, owner 2026-12-18: the
# product asks no consent per SIM, data follows Android's switch). The test
# unit is also used with a SIM whose data costs money (CLAUDE.md): unless the
# DataSIM is in, close the radio service's kill switch so no mobile data
# can happen whatever the switch says. Needs adb root (persist.* property).
# Returns 0 only when it is certain no costly data can happen: no SIM at all
# (every slot ABSENT), the DataSIM, or a non-DataSIM with the switch set
# to 0 and read back. Anything else (no root and not DataSIM/no SIM, SIM not
# loaded after 60 s, property not set) returns 1, and every caller stops.
# It never writes 1: a DataSIM data test sets that by hand (section 26).
sim_guard() {
	local op st="" i f settled v now
	for i in $(seq 60); do
		st=$(adb -s $S shell getprop gsm.sim.state 2>/dev/null | tr -d '\r')
		settled=1; [ -n "$st" ] || settled=0
		for f in $(echo "$st" | tr ',' ' '); do case $f in LOADED|ABSENT) ;; *) settled=0 ;; esac; done
		[ $settled = 1 ] && break
		sleep 1
	done
	op=$(adb -s $S shell getprop gsm.sim.operator.alpha 2>/dev/null | tr -d '\r')
	adb -s $S shell svc data disable > /dev/null 2>&1
	if [ "$(adb -s $S shell id -u 2>/dev/null | tr -d '\r')" != 0 ]; then
		adb -s $S root > /dev/null 2>&1 && sleep "${TB_SETTLE:-3}" && wait_adb 30
	fi
	v=$(adb -s $S shell getprop persist.vendor.radio.open.data 2>/dev/null | tr -d '\r')
	if [ "$settled" = 1 ] && [ -z "$(echo "$st" | tr ',' '\n' | grep -vx ABSENT)" ]; then
		echo "sim guard: no SIM (state '$st'): nothing to guard; persist.vendor.radio.open.data=${v:-unset}"
		return 0
	fi
	if [ "$(adb -s $S shell id -u 2>/dev/null | tr -d '\r')" != 0 ]; then
		if [ "$settled" = 1 ] && [ "$op" = DataSIM ]; then
			echo "sim guard: adb is not root, SIM is DataSIM: persist.vendor.radio.open.data=${v:-unset} left as it is, data follows Android's switch"
			return 0
		fi
		echo "sim guard: FAILED: adb is not root and the SIM is '${op:-unknown}' (state '${st:-unknown}'), not confirmed DataSIM or absent: persist.vendor.radio.open.data NOT set (reads '${v:-unset}'), mobile data may be on with a SIM that costs money. Stopping; turn the data switch off now." >&2
		return 1
	fi
	if [ "$settled" = 1 ] && [ "$op" = DataSIM ]; then
		echo "sim guard: SIM operator is DataSIM: persist.vendor.radio.open.data=${v:-unset} left as it is (0 keeps data off: set 1 by hand for a data test, back to 0 after), mobile data follows Android's switch"
		return 0
	fi
	adb -s $S shell setprop persist.vendor.radio.open.data 0 > /dev/null 2>&1
	now=$(adb -s $S shell getprop persist.vendor.radio.open.data 2>/dev/null | tr -d '\r')
	if [ "$now" = 0 ]; then
		echo "sim guard: SIM operator is '${op:-none}' (state '${st:-unknown}'), not DataSIM: set persist.vendor.radio.open.data 0 (was '${v:-unset}'): no mobile data"
		return 0
	fi
	echo "sim guard: FAILED: could not set persist.vendor.radio.open.data 0 (reads '$now'): mobile data may be on with a SIM that costs money. Stopping; turn the data switch off now." >&2
	return 1
}
# `test-boot.sh sim-guard`: the same check on the running phone, for after a
# SIM swap (the guard otherwise runs once per boot).
do_simguard() {
	is_mainline || die "the mainline product isn't running"
	adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed (exit 6)"
	data_verdict
}

to_fastboot() {
	# Since #176 (m4-176a and later) the mainline kernel has qcom-pon built
	# in and "reboot bootloader" from it reaches fastboot. Older images
	# have no reboot modes and end in LineageOS, which doesn't finish
	# booting on the mainline product's /data and may still report its
	# vendor value ("doha") for ro.product.device, but its adbd answers:
	# then any device that isn't the mainline product will do for a
	# second "reboot bootloader".
	if is_mainline; then
		adb -s $S reboot bootloader
		bgwait 300 "until fastboot devices | grep -q $S || { d=\$(adb -s $S shell getprop ro.product.device 2>/dev/null | tr -d '\r'); [ -n \"\$d\" ] && [ \"\$d\" != amogus_doha_mainline ]; }; do sleep 2; done" ||
			die "neither fastboot nor LineageOS came up after leaving the mainline product"
	fi
	fastboot devices | grep -q $S || { [ -n "$(state)" ] && adb -s $S reboot bootloader; }
	bgwait 90 "until fastboot devices | grep -q $S; do sleep 1; done" ||
		die "phone not in fastboot"
	slot_a
}

# The whole logcat, minus lines that name other people's Wi-Fi networks,
# and with every MAC address masked (BSSIDs, Bluetooth neighbours).
# Since M7c (#186) Wi-Fi scans at boot (LineageOS turns it on by default),
# and the platform's PasspointManager logs "ANQP entry not found for:
# <BSSID>:<...>" for neighbours' access points at debug level (the only
# such lines wifi-check.sh's privacy check found in m7c-186b).
save_logcat() { # file
	adb -s $S logcat -d -b all 2>&1 | grep -v 'PasspointManager: ANQP' |
		sed -E 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<mac>/g' > "$1"
}

wait_adb() { # seconds
	bgwait "$1" "until adb devices | grep -q \"^$S\"[[:space:]]device; do sleep 2; done" || return 1
	# a bigger logd ring so a later `logcat -d` doesn't lose the phone process's
	# lines (p1223b's 5-minute capture lost them, #360); lines already pruned stay lost
	timeout -k 2 10 adb -s $S shell logcat -G 16M > /dev/null 2>&1 || true
}

do_run() {
	local dir=$1 run=$2 super=${3:-} att=${4:-0}
	valid_run "$run"
	local L=$LOGS/$run f
	# Everything the run needs is checked before the phone is touched: a
	# missing super image used to fail only after the erase (#232).
	img_check "$dir/boot.img" "$att"
	if [ "$super" = super ]; then
		for f in super_system.img super_vendor.img; do
			[ -f "$dir/$f" ] && [ -r "$dir/$f" ] || die "no readable $f in $dir (needed for super); nothing done"
		done
	fi
	mkdir -p "$L"
	to_fastboot
	mark_wiped "run $run: fastboot erase userdata"
	fastboot -s $S erase userdata > "$L/fastboot.txt" 2>&1 || die "erase userdata failed"
	if [ "$super" = super ]; then
		fastboot -s $S flash system_b "$dir/super_system.img" >> "$L/fastboot.txt" 2>&1 ||
			die "flash system_b failed ($L/fastboot.txt); system_b may be partly written, vendor_b untouched"
		fastboot -s $S flash vendor_b "$dir/super_vendor.img" >> "$L/fastboot.txt" 2>&1 ||
			die "flash vendor_b failed ($L/fastboot.txt); system_b was ALREADY written with the new image, so slot B's super is mismatched: no boot-fresh or restart until a 'run ... super' succeeds"
	fi
	fastboot -s $S boot "$dir/boot.img" >> "$L/fastboot.txt" 2>&1 || die "fastboot boot failed"
	local t0; t0=$(date +%s)
	# The bootloader can stay listed by `fastboot devices` for a moment
	# after `fastboot boot` returns; without this wait the check below
	# took that for "the boot ended in fastboot" (run m5-180a-run1, #180).
	bgwait 60 "while fastboot devices | grep -q $S; do sleep 1; done"
	# adb "device" (mainline or LineageOS), adb "recovery" (a reboot with
	# reason recovery) or fastboot (reason bootloader).
	bgwait 900 "until adb devices | grep -Eq \"^$S[[:space:]]+(device|recovery)\" || fastboot devices | grep -q $S; do sleep 2; done" ||
		die "no adb or fastboot after 900 s"
	if fastboot devices | grep -q $S; then
		die "the boot ended in fastboot (a reboot with reason bootloader?); ramoops is cleared there, no log"
	fi
	if [ "$(state)" = recovery ]; then
		echo "the boot ended in LineageOS recovery (a reboot with reason recovery?); rebooting to LineageOS for pstore"
		adb -s $S reboot
		sleep 10
		wait_adb 300 || die "LineageOS didn't come up from recovery"
	fi
	sleep "${TB_SETTLE:-5}"
	local dev; dev=$(adb -s $S shell getprop ro.product.device | tr -d '\r')
	echo "adb after $(( $(date +%s) - t0 )) s: $dev"
	if [ "$dev" = amogus_doha_mainline ]; then
		unmark_wiped
		# adb answers ~15 s before boot_completed on a first boot (#236);
		# wait up to 180 s, then save the logs anyway.
		bgwait 180 "until [ \"\$(adb -s $S shell getprop sys.boot_completed | tr -d '\r')\" = 1 ]; do sleep 2; done" ||
			echo "sys.boot_completed not 1 after 180 s; saving logs anyway"
		wait_adb 60 || echo "adb gone after the wait; the saved logs may be empty"
		adb -s $S shell 'uname -a; cat /proc/uptime' > "$L/uname.txt"
		adb -s $S shell getprop > "$L/getprop.txt"
		adb -s $S shell dmesg > "$L/dmesg.txt" 2>&1
		save_logcat "$L/logcat.txt"
		echo "mainline Android is up; logs in $L"
		adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
		sim_guard || { echo "test-boot.sh: FAILED: sim guard (exit 6)" >&2; return 6; }
		data_verdict | tee "$L/data-verdict.txt" | grep -v '^$'
		grep -q '^PASS\|no SIM' "$L/data-verdict.txt"
		return $?
	fi
	[ -n "$dev" ] && unmark_wiped
	# Back in LineageOS: the 4.14 shell can read pstore without root
	pull_pstore "$L"
	echo "mainline boot ended; pstore in $L: $(cd "$L" && ls ./*ramoops* 2>/dev/null | tr '\n' ' ')"
	cfi_verdict "$L"
	grep -a 'Restarting system\|Reboot start' "$L/console-ramoops-0.txt" 2>/dev/null | tail -2
	# A failed mainline boot is a failed run, whatever the text says (#232)
	echo "test-boot.sh: FAILED: mainline didn't come up, '${dev:-nothing}' did (exit 5)" >&2
	return 5
}

# pull_pstore <dir>: the pstore records into <dir>/<name>.txt. `ls` of
# /sys/fs/pstore is denied to the 4.14 shell, so probe by name: console and
# pmsg as before, dmesg-ramoops-0..9 (a panic plus a later oops make
# several; #364). A missing record is not an error, just no file.
pull_pstore() {
	local L=$1 f
	for f in console-ramoops-0 pmsg-ramoops-0 dmesg-ramoops-0 dmesg-ramoops-{1..9}; do
		adb -s $S shell cat /sys/fs/pstore/$f > "$L/$f.txt" 2>/dev/null || rm -f "$L/$f.txt"
		[ -s "$L/$f.txt" ] || [ "$f" = console-ramoops-0 ] || [ "$f" = dmesg-ramoops-0 ] || rm -f "$L/$f.txt"
	done
}

# cfi_verdict <dir>: one line, whether the pulled pstore text has a kCFI
# report. A grep, not hardening-check.sh: pstore text has no boot marker, so
# that script would say INCONCLUSIVE. Informational, never changes the exit
# status (#364: a CFI panic is a timer return to LineageOS with this text).
cfi_verdict() {
	local L=$1 n files
	files=$(cd "$L" && ls console-ramoops-0.txt dmesg-ramoops-*.txt 2>/dev/null | tr '\n' ' ')
	if [ -z "$files" ]; then echo "CFI verdict: UNKNOWN (no console or dmesg pstore pulled)"; return 0; fi
	n=$(cd "$L" && cat $files | grep -a -c 'CFI failure\|Oops - CFI')
	if [ "${n:-0}" -gt 0 ]; then
		echo "CFI verdict: CFI FAILURE x$n in pstore ($files)"
		(cd "$L" && grep -a -h 'CFI failure\|Oops - CFI' $files | head -3 | sed 's/^/        /')
	else echo "CFI verdict: none in pstore ($files)"; fi
}

do_watch() {
	local run=$1 min=${2:-6}
	local L=$LOGS/$run
	case $min in ''|*[!0-9]*) die "minutes must be a number: $min" ;; esac
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3 && wait_adb 60
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] ||
		echo "warning: adb root refused, dmesg and some logcat buffers will be incomplete"
	# CLAUDE.md, after every wipe: no mobile data for provisioning.
	adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed: stopping before any more tests"
	local i n=$(( min * 2 ))
	for i in $(seq 0 "$n"); do
		echo "$(date +%T) up=$(adb -s $S shell "cut -d' ' -f1 /proc/uptime" | tr -d '\r')" \
			"system_server=$(adb -s $S shell pidof system_server | tr -d '\r')" \
			"zygote64=$(adb -s $S shell pidof zygote64 | tr -d '\r')" \
			"surfaceflinger=$(adb -s $S shell pidof surfaceflinger | tr -d '\r')" \
			"boot_completed=$(adb -s $S shell getprop sys.boot_completed | tr -d '\r')" | tee -a "$L/pids.txt"
		[ "$i" -lt "$n" ] && sleep 30
	done
	is_mainline || die "the mainline product is gone (rebooted?); pids in $L/pids.txt, no logs saved"
	adb -s $S shell getprop > "$L/getprop.txt"
	adb -s $S shell ps -A -o PID,PPID,USER,STIME,NAME > "$L/ps.txt"
	adb -s $S shell dmesg > "$L/dmesg.txt" 2>&1
	save_logcat "$L/logcat.txt"
	adb -s $S logcat -d -b crash > "$L/logcat-crash.txt" 2>&1
	echo "logs in $L"
}

do_input() {
	local run=$1
	local L=$LOGS/$run O
	O=$L/input.txt
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	# Without root dmesg is restricted and the kernel-line sections would
	# be empty, which reads like "no touch errors".
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused; no reliable kernel log"
	local tl='ft8719|hx83112a|focaltech|himax|pm8941|gpio-keys|doha-variant'
	# One line of counters: SPI controller and touch INT interrupts,
	# summed over all CPUs (a firmware download is hundreds of SPI
	# interrupts; the controller pulses INT when its firmware starts; the
	# touch IRQ is named after its SPI device, spiN.0), the LCDB bias
	# regulators (off while the panel is off, #154) and Android's display
	# state.
	irqsum() { # /proc/interrupts on stdin, regex for the IRQ name
		tr -d '\r' | awk -v re="$1" '$NF ~ re { for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i } END { print s + 0 }'
	}
	snap() {
		local irqs; irqs=$(adb -s $S shell cat /proc/interrupts)
		echo "spi_irq=$(irqsum '^4a88000[.]spi$' <<< "$irqs") touch_int=$(irqsum '^spi[0-9]+[.]0$' <<< "$irqs") $(adb -s $S shell "$rest" | tr -d '\r')"
	}
	local rest='echo "up=$(cut -d" " -f1 /proc/uptime) lcdb=$(for r in /sys/class/regulator/*; do case $(cat $r/name) in lcdb*) echo -n "$(cat $r/name):$(cat $r/state) ";; esac; done)$(dumpsys display 2>/dev/null | grep -m1 -o "mScreenState=[A-Z_]*") $(dumpsys power 2>/dev/null | grep -m1 -o "mWakefulness=[A-Za-z]*")"'
	{
		echo "== uptime $(adb -s $S shell cat /proc/uptime | tr -d '\r')"
		echo "== /proc/bus/input/devices"; adb -s $S shell cat /proc/bus/input/devices
		echo "== getevent -p"; adb -s $S shell getevent -p
		echo "== touch firmware in /vendor"; adb -s $S shell ls -l /vendor/firmware/
		echo "== kernel lines (input, touch; any touch error shows here)"; adb -s $S shell dmesg | grep -Ei "$tl" | grep -v 'avc:'
		echo "== dumpsys input (devices)"; adb -s $S shell dumpsys input | sed -n '/Input Reader State/,/Configuration:/p' | grep -E 'Device [0-9]+:|Sources|KeyLayoutFile|ConfigurationFile|DeviceType|AssociatedDisplay'
		echo "== blank/unblank: KEYCODE_SLEEP, 10 s (Dozing first, then Asleep: panel off), KEYCODE_WAKEUP"
		echo "before:    $(snap)"
		for i in 1 2; do
			adb -s $S shell input keyevent KEYCODE_SLEEP; sleep 10
			echo "asleep $i:  $(snap)"
			adb -s $S shell input keyevent KEYCODE_WAKEUP; sleep 5
			echo "awake $i:   $(snap)"
		done
		echo "== kernel lines after the cycles"; adb -s $S shell dmesg | grep -Ei "$tl" | grep -v 'avc:' | tail -20
		echo "== interrupts"; adb -s $S shell cat /proc/interrupts | grep -Ei 'spi|pwrkey|resin|volume'
	} > "$O" 2>&1
	echo "input state in $O"
}

do_gpu() {
	local run=$1
	local L=$LOGS/$run O
	O=$L/gpu.txt
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused; no reliable kernel log"
	# Kernel lines of the GPU (adreno, msm_gpu, a6xx), and any fault,
	# hang or recovery of it: msm logs those at error level.
	local kl='adreno|a6xx|msm_gpu|[^a-z]gpu|zap|sqe|hangcheck|recover|[^a-z]fault|smmu|iommu'
	local dev='/sys/class/devfreq/5900000.gpu'
	{
		echo "== uptime $(adb -s $S shell cat /proc/uptime | tr -d '\r') boot_completed=$(adb -s $S shell getprop sys.boot_completed | tr -d '\r')"
		echo "== properties"; adb -s $S shell getprop | grep -E 'ro.hardware.(egl|vulkan|gralloc)|persist.graphics.egl|renderengine|hwui.(renderer|use_vulkan)|ro.gfx'
		echo "== SurfaceFlinger"; adb -s $S shell dumpsys SurfaceFlinger | grep -E -A1 '^GLES:|RenderEngine|Skia' | head -8
		echo "== GPU firmware in /vendor"; adb -s $S shell 'ls -l /vendor/firmware/a630_sqe.fw /vendor/firmware/qcom/sm6125/motorola/doha/a610_zap.*'
		echo "== processes with the render node open"; adb -s $S shell 'for p in /proc/[0-9]*; do ls -l $p/fd 2>/dev/null | grep -q renderD128 && echo "$(cat $p/comm)"; done | sort | uniq -c'
		echo "== GPU devfreq before"; adb -s $S shell "cat $dev/cur_freq $dev/available_frequencies $dev/governor 2>&1"
		echo "== UI work: Settings, 6 swipes, notification shade"
		adb -s $S shell am start -W -a android.settings.SETTINGS | grep -E 'Status|TotalTime'
		for i in 1 2 3; do
			adb -s $S shell input swipe 540 1800 540 500 300; sleep 1
			adb -s $S shell input swipe 540 500 540 1800 300; sleep 1
		done
		adb -s $S shell cmd statusbar expand-notifications; sleep 2
		adb -s $S shell cmd statusbar collapse; sleep 2
		echo "== GPU devfreq after"; adb -s $S shell "cat $dev/cur_freq; cat $dev/trans_stat 2>&1 | tail -12"
		for p in com.android.settings com.android.systemui; do
			echo "== gfxinfo $p"
			adb -s $S shell dumpsys gfxinfo $p | grep -E 'Pipeline|Total frames|Janky|percentile|GPU' | head -12
		done
		echo "== turnip: cmd gpu vkjson (summary)"
		adb -s $S shell cmd gpu vkjson 2>&1 | tr ',' '\n' | grep -E '"(apiVersion|driverVersion|deviceName|driverName|driverInfo)"' | head -8
		echo "== kernel GPU lines (all since boot)"; adb -s $S shell dmesg | grep -Ei "$kl" | grep -v 'avc:' | tail -60
		echo "== logcat: Mesa, EGL, RenderEngine, gralloc"; adb -s $S logcat -d -b all | grep -Ei 'mesa|freedreno|libEGL|EGL_|RenderEngine|gralloc|swiftshader' | grep -v 'avc:' | tail -60
	} > "$O" 2>&1
	echo "GPU state in $O"
}

do_bt() {
	local run=$1
	local L=$LOGS/$run O snoop
	O=$L/bt.txt
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused"
	local A="adb -s $S shell"
	# The phone's own address: compared on the phone, never printed whole
	# Android masks the address in dumpsys (XX:XX:XX:XX:ab:cd); the stack
	# stores the controller's address in settings (bluetooth_address) once
	# it is on. Compared on the phone; only the verdict is printed.
	local addr_check='a=$(getprop ro.boot.btmacaddr | tr a-f A-F); b=$(settings get secure bluetooth_address | tr a-f A-F); c=$(dumpsys bluetooth_manager | sed -n "s/^ *Address: *//p" | head -1 | tr a-f A-F); echo "adapter address (settings) matches ro.boot.btmacaddr: $([ -n "$a" ] && [ "$a" = "$b" ] && echo yes || echo NO); dumpsys address ends like it: $([ -n "$a" ] && [ "${c#XX:XX:XX:XX:}" = "${a#??:??:??:??:}" ] && echo yes || echo NO)"'
	local state='dumpsys bluetooth_manager 2>/dev/null | grep -m3 -E "^ *(State|Address|Name):" | sed -E "s/(Address: *)[0-9A-Fa-fX:]+/\\1(masked)/"'
	cycle() { # on|off
		local want; [ "$1" = on ] && want=STATE_ON || want=STATE_OFF
		local t0; t0=$(date +%s%N)
		$A cmd bluetooth_manager "$([ "$1" = on ] && echo enable || echo disable)"
		if $A cmd bluetooth_manager wait-for-state:$want; then
			echo "-> $want after $(( ($(date +%s%N) - t0) / 1000000 )) ms"
		else
			echo "-> $want NOT reached (wait-for-state failed after $(( ($(date +%s%N) - t0) / 1000000 )) ms)"
		fi
	}
	# The snoop log holds other people's addresses: whatever happens, turn
	# it off and delete it (and give the screen back its timeout)
	snoop_off() {
		$A 'setprop persist.bluetooth.btsnooplogmode disabled; rm -f /data/misc/bluetooth/logs/btsnoop_hci.log /data/misc/bluetooth/logs/btsnoop_hci.log.last; svc power stayon false' > /dev/null 2>&1
	}
	trap snoop_off EXIT INT TERM
	{
		echo "== uptime $($A cat /proc/uptime | tr -d '\r') boot_completed=$($A getprop sys.boot_completed | tr -d '\r')"
		echo "== services"; $A getprop | grep -E 'init.svc.(doha_btaddr|vendor.bluetooth-default)|bluetooth'
		echo "== ro.boot.btmacaddr present: $($A 'getprop ro.boot.btmacaddr | grep -cE "^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$"')"
		echo "== /dev/rfkill, rfkill state, hci"; $A 'ls -l /dev/rfkill; for r in /sys/class/rfkill/rfkill*; do echo "$r $(cat $r/type $r/name $r/soft $r/hard)"; done; ls /sys/class/bluetooth'
		echo "== logcat: doha_btaddr, the HAL"; $A logcat -d -b all | grep -E 'doha_btaddr|bluetooth.service.default|BluetoothHci' | grep -v 'avc:' | tail -40
		echo "== kernel Bluetooth lines"; $A dmesg | grep -Ei 'bluetooth|hci0|qca|rfkill' | grep -v 'avc:' | tail -40
		echo "== com.android.bluetooth: pid $($A pidof com.android.bluetooth | tr -d '\r'), crashes in the crash buffer: $($A logcat -d -b crash | grep -c 'Process: com.android.bluetooth')"
		echo "== state before"; $A "$state"
		echo "== HCI snoop log on, Bluetooth off"
		$A setprop persist.bluetooth.btsnooplogmode full
		cycle off
		$A rm -f /data/misc/bluetooth/logs/btsnoop_hci.log
		echo "== Bluetooth on"; cycle on
		$A "$state"; $A "$addr_check"
		echo "== discovery: Settings, pair new device, 40 s"
		$A 'svc power stayon true; input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard' > /dev/null 2>&1
		$A am start -W -a android.settings.BLUETOOTH_PAIRING_SETTINGS | grep -E 'Status|Activity'
		sleep 40
		$A input keyevent KEYCODE_HOME
		snoop=$(mktemp)
		adb -s $S pull /data/misc/bluetooth/logs/btsnoop_hci.log "$snoop" > /dev/null 2>&1 &&
			python3 -I "$HERE/btsnoop-count.py" "$snoop"
		rm -f "$snoop"
		echo "== off/on cycle (snoop log off)"; cycle off; snoop_off; cycle on; $A "$state"; $A "$addr_check"
		echo "== com.android.bluetooth: pid $($A pidof com.android.bluetooth | tr -d '\r'), crashes in the crash buffer: $($A logcat -d -b crash | grep -c 'Process: com.android.bluetooth')"
		echo "== kernel lines since the first enable"; $A dmesg | grep -Ei 'bluetooth|hci0|qca' | grep -v 'avc:' | tail -25
		echo "== logcat: the HAL and the stack's errors"; $A logcat -d -b all | grep -E 'bluetooth.service.default|BluetoothHci|bt_stack|bluetooth.*(FATAL|Abort|abort)' | grep -viE '([0-9A-F]{2}:){5}[0-9A-F]{2}' | grep -v 'avc:' | tail -40
	} > "$O" 2>&1
	snoop_off
	trap - EXIT INT TERM
	echo "Bluetooth state in $O"
}

do_modem() {
	local run=$1
	local L=$LOGS/$run O
	O=$L/modem.txt
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused"
	local A="adb -s $S shell"
	local efs='/dev/block/by-name/modemst1 /dev/block/by-name/modemst2 /dev/block/by-name/fsc /dev/block/by-name/fsg_a /dev/block/by-name/fsg_b'
	# CLAUDE.md: no mobile data. There is no RIL yet, but say so anyway.
	$A 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed: stopping before any more tests"
	# The EFS hashes stay on the phone only for the test minute
	trap "$A rm -f /data/local/tmp/efs-before.sha > /dev/null 2>&1" EXIT INT TERM
	{
		echo "== uptime $($A cat /proc/uptime | tr -d '\r') boot_completed=$($A getprop sys.boot_completed | tr -d '\r')"
		echo "== services and properties"
		$A getprop | grep -E 'init.svc.vendor.(tqftpserv|rmtfs|doha_rmtfs_prep)|vendor.doha.efs_ro|init.svc_debug_pid.vendor.(tqftpserv|rmtfs)'
		echo "== rmtfs command line: $($A 'tr "\0" " " < /proc/$(pidof rmtfs)/cmdline')"
		echo "== EFS partitions: kernel read-only flag"
		$A "for p in $efs; do echo \"\$p ro=\$(blockdev --getro \$p)\"; done"
		$A "sha256sum $efs > /data/local/tmp/efs-before.sha"
		echo "== remoteprocs"
		$A 'for r in /sys/class/remoteproc/remoteproc*; do echo "$r: $(cat $r/name) $(cat $r/state) $(cat $r/firmware)"; done'
		echo "== logcat: doha-rmtfs-prep"; $A logcat -d -b all -s doha-rmtfs-prep | grep -v '^-' |
			grep . || echo "(not in logcat any more: it has wrapped, see the run's logcat.txt)"
		echo "== logcat: rmtfs (I/O lines counted below)"
		$A logcat -d -b all -s rmtfs | grep -v '^-' | grep -v 'avc:' | grep -vE '\[RMTFS\] +(read|write) |iovec|packet; from|del_client' | head -40
		echo "rmtfs I/O lines: $($A logcat -d -b all -s rmtfs | grep -cE '\[RMTFS\] +(read|write) ') (read $($A logcat -d -b all -s rmtfs | grep -cE '\[RMTFS\] +read ') write $($A logcat -d -b all -s rmtfs | grep -cE '\[RMTFS\] +write ')), iovec requests $($A logcat -d -b all -s rmtfs | grep -c 'iovec')"
		echo "== logcat: tqftpserv (served files, then the rest counted)"
		$A logcat -d -b all -s tqftpserv | grep -v '^-' | grep -E 'opened for reading' | sed -E 's/.*tqftpserv: //; s/ from [0-9]+:[0-9]+//' | sort | uniq -c
		echo "files the modem didn't get:"
		$A logcat -d -b all -s tqftpserv | grep -E 'unable to open' | sed -E 's/.*unable to open //; s/ \([0-9]+\), reject//' | sort | uniq -c
		echo "== QRTR services (qrtr-lookup)"
		$A qrtr-lookup > "$L/qrtr-lookup.txt" 2>&1
		echo "services on node 0 (modem): $(awk '$1 ~ /^[0-9]+$/ && $4 == 0' "$L/qrtr-lookup.txt" | wc -l), all: $(grep -cE '^ *[0-9]+ ' "$L/qrtr-lookup.txt")"
		grep -E 'WLAN|NAS|DMS|UIM|IPA|Remote|File|EFS|Test' "$L/qrtr-lookup.txt" | head -20
		# logcat's kernel buffer: the ring buffer loses the boot to avc lines
		echo "== kernel: remoteproc, modem, QRTR, rmtfs"
		$A logcat -d -b kernel | grep -Ei 'remoteproc|q6v5|mpss|qrtr|qcom_pd|pdr' | grep -v 'avc:' | tail -30
		echo "== wlan0 and ath10k"
		$A 'ls -d /sys/class/net/wlan0 && cat /sys/class/net/wlan0/operstate; readlink /sys/class/net/wlan0/device'
		$A logcat -d -b kernel | grep -Ei 'ath10k|wlan0|cfg80211|wlfw' | grep -v 'avc:' | tail -25
		echo "== mobile data (no rmnet/mobile data expected)"
		data_verdict || DATA_BAD=1
		echo "== 60 s later"
		sleep 60
		$A 'for r in /sys/class/remoteproc/remoteproc*; do echo "$r: $(cat $r/name) $(cat $r/state)"; done'
		echo "modem or WLAN firmware crashes in the kernel log: $($A logcat -d -b kernel | grep -v 'avc:' | grep -ciE 'remoteproc.*(crash|recover)|q6v5.*(fatal|watchdog)|fatal error received|ath10k.*crash|PDM:')"
		echo "rmtfs pid $($A pidof rmtfs | tr -d '\r'), tqftpserv pid $($A pidof tqftpserv | tr -d '\r')"
		echo "EFS contents unchanged over the minute: $($A "sha256sum -c /data/local/tmp/efs-before.sha > /dev/null 2>&1 && echo yes || echo NO; rm -f /data/local/tmp/efs-before.sha")"
	} > "$O" 2>&1
	$A rm -f /data/local/tmp/efs-before.sha > /dev/null 2>&1
	trap - EXIT INT TERM
	echo "modem state in $O"
	grep -E '^(PASS|FAIL|UNKNOWN) mobile data' "$O"
	[ "${DATA_BAD:-0}" = 0 ]
}

do_wifi() {
	local run=$1 cycles=${2:-2}
	local L=$LOGS/$run O rc
	O=$L/wifi.txt
	case $cycles in ''|*[!0-9]*) die "cycles must be a number: $cycles" ;; esac
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	# the check turns Wi-Fi off: over adb-over-TCP that would strand the phone
	# (doha_android#87, review 809a). The serial is host:port, or adb says so.
	# Wireless debugging names the device adb-<serial>-xxxx._adb-tls-connect._tcp (no colon).
	# The phone-side script checks too (properties, adb_wifi_enabled, listeners).
	case "$S $(timeout -k 2 20 adb -s $S get-serialno 2>/dev/null | tr -d '\r')" in
	*:*|adb-*|*" adb-"*|*_adb-tls-connect*) echo "test-boot.sh: REFUSED: adb reaches the phone over Wi-Fi ($S): Wi-Fi off would strand it; use USB" >&2; exit 2 ;;
	esac
	case $S in *[!A-Za-z0-9._-]*) die "serial has odd characters: $S" ;; esac
	timeout -k 2 30 adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(timeout -k 2 20 adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused"
	# CLAUDE.md: no mobile data (there is no RIL yet; say so anyway)
	timeout -k 2 30 adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed: stopping before the Wi-Fi check"
	timeout -k 2 60 adb -s $S push "$HERE/wifi-check.sh" "$HERE/wifi-guard.sh" /data/local/tmp/ > /dev/null || die "push failed"
	# The check takes a few minutes (scans, off/on cycles). It is bounded on the phone
	# (timeout 780 s, TERM runs its Wi-Fi restore, KILL 60 s later); the host's 900 s
	# is for a dead adb, which kills only the adb client, not the phone script.
	# Its exit status is the verdict: 0 PASS, 1 FAIL, 3 INCONCLUSIVE or REFUSED,
	# 4 Wi-Fi NOT RESTORED (124/137: the phone-side bound hit). adb passes it on.
	timeout -k 2 900 adb -s $S shell "DOHA_ADB_SERIAL=$S timeout -k 60 780 sh /data/local/tmp/wifi-check.sh $cycles" > "$O" 2>&1
	rc=$?
	if [ $rc = 124 ] || [ $rc = 137 ] && ! grep -q '^== privacy check' "$O"; then
		# the host bound ran out: the phone script may still run (and restore Wi-Fi): leave its files
		echo "wifi-check.sh timed out on the host (exit $rc): it may still run on the phone; its files are left in /data/local/tmp"
	else
		timeout -k 2 30 adb -s $S shell rm -rf /data/local/tmp/wifi-check.sh /data/local/tmp/wifi-guard.sh /data/local/tmp/doha-wifi > /dev/null 2>&1
	fi
	# the phone-side `timeout` returns 124/137 whatever the script did: if its restore already
	# printed NOT RESTORED (the TERM ran it), the verdict is still 4 (4 > 1 > 3 > 0)
	if grep -q '^NOT RESTORED' "$O" && [ $rc != 4 ]; then echo "wifi-check.sh exit $rc, but its restore printed NOT RESTORED: exit 4"; rc=4; fi
	echo "Wi-Fi state in $O"
	echo "wifi-check.sh exit $rc (0 PASS, 1 FAIL, 3 INCONCLUSIVE or REFUSED, 4 NOT RESTORED, 124/137 timed out): $(grep '^INCONCLUSIVE\|^REFUSED\|^NOT RESTORED' "$O" | head -3 | tr '\n' ' ')"
	return $rc
}

do_audio() {
	local run=$1
	local L=$LOGS/$run f
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused"
	adb -s $S push "$HERE/audio-check.sh" /data/local/tmp/audio-check.sh > /dev/null || die "push failed"
	# the script bounds itself on the phone (timeout -k 2 on every tool); this bound
	# is for a dead adb. Its exit status is the verdict: 0 PASS, 1 FAIL, 2 refused, 3 INCONCLUSIVE
	timeout -k 2 300 adb -s $S shell sh /data/local/tmp/audio-check.sh > "$L/audio.txt" 2>&1
	echo "audio-check.sh exit $? (0 PASS, 1 FAIL, 2 refused, 3 INCONCLUSIVE): $(grep '^RESULT\|^REFUSED\|^NOT RESTORED' "$L/audio.txt" | tr '\n' ' ')"
	valid_run "$run"
	rm -rf "${L:?}/audio"; mkdir -p "$L/audio"
	adb -s $S pull /data/local/tmp/doha-audio/. "$L/audio" > /dev/null || die "pull failed"
	adb -s $S shell rm -rf /data/local/tmp/audio-check.sh /data/local/tmp/doha-audio > /dev/null 2>&1
	: > "$L/audio-levels.txt"
	for f in "$L"/audio/*.wav; do
		python3 -I "$HERE/audio-level.py" "$f" >> "$L/audio-levels.txt"
	done
	echo "audio state in $L/audio.txt, levels in $L/audio-levels.txt"
}

do_audioinit() {
	local run=$1
	local L=$LOGS/$run
	mkdir -p "$L"
	is_mainline || die "the mainline product isn't running"
	adb -s $S root > /dev/null 2>&1 && sleep 3
	wait_adb 60 || die "adb didn't come back after adb root"
	[ "$(adb -s $S shell id -u | tr -d '\r')" = 0 ] || die "adb root refused"
	timeout -k 2 60 adb -s $S push "$HERE/audio-init-check.sh" /data/local/tmp/audio-init-check.sh > /dev/null || die "push failed"
	# 20 min: the script waits up to 40 s a step. If timeout kills adb the phone script gets no
	# signal (no tty); its next write hits SIGPIPE, it traps that, logs to
	# /data/local/tmp/audio-init-check.log and restores then (rc 4 NOT RESTORED if that fails)
	timeout -k 2 1200 adb -s $S shell sh /data/local/tmp/audio-init-check.sh > "$L/audio-init.txt" 2>&1
	local rc=$?
	timeout -k 2 20 adb -s $S shell rm -f /data/local/tmp/audio-init-check.sh > /dev/null 2>&1
	echo "audio init checks in $L/audio-init.txt (exit $rc; 0 PASS, 1 FAIL, 2 refused, 3 INCONCLUSIVE, 4 NOT RESTORED): $(tail -1 "$L/audio-init.txt" | tr -d '\r')"
}

# Restart the running mainline image, keeping /data (#252). `adb reboot`
# lands on slot A (LineageOS), which hangs on the mainline /data. So: adb
# `reboot bootloader`, then a RAM boot of <imagedir>/boot.img, as `run` does.
# Don't `set_active b`: boot_b holds an old LineageOS boot image that doesn't
# fit mainline's system_b, so slot B always lands in fastboot, and with B
# active the bring-up timer no longer reaches LineageOS. Never erases userdata.
do_restart() {
	local dir=$1 att=${2:-0}
	img_check "$dir/boot.img" "$att"
	is_mainline || die "the mainline image isn't running"
	adb -s $S reboot bootloader
	bgwait 90 "until fastboot devices | grep -q $S; do sleep 1; done" ||
		die "no fastboot after reboot bootloader"
	slot_a
	fastboot -s $S boot "$dir/boot.img" > /dev/null 2>&1 || die "fastboot boot failed"
	wait_adb 300 || die "mainline didn't come up after fastboot boot"
	is_mainline || die "adb is up but it isn't the mainline product"
	adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed after the restart: turn the data switch off now"
	echo "mainline restarted"
}

# First mainline boot after a return to LineageOS: its /data carries
# LineageOS's encryption policy, which mainline can't use (it lands in
# recovery), so erase userdata first. Opt-in: `restart` stays /data-keeping.
do_boot_fresh() {
	local dir=$1 att=${2:-0}
	img_check "$dir/boot.img" "$att"
	to_fastboot
	mark_wiped "boot-fresh: fastboot erase userdata"
	fastboot -s $S erase userdata > /dev/null 2>&1 || die "erase userdata failed"
	fastboot -s $S boot "$dir/boot.img" > /dev/null 2>&1 || die "fastboot boot failed"
	wait_adb 300 || die "mainline didn't come up after fastboot boot"
	is_mainline || die "adb is up but it isn't the mainline product"
	unmark_wiped
	adb -s $S shell 'settings put global device_provisioning_mobile_data 0; svc data disable' > /dev/null 2>&1
	sim_guard || die "sim guard failed after the boot: turn the data switch off now"
	echo "mainline booted on fresh /data"
}

do_back() {
	to_fastboot
	mark_wiped "back: fastboot erase userdata"
	fastboot -s $S erase userdata > /dev/null 2>&1 || die "erase userdata failed"
	fastboot -s $S reboot > /dev/null 2>&1
	wait_adb 300 || die "LineageOS didn't come up"
	unmark_wiped
	echo "LineageOS: $(adb -s $S shell getprop ro.lineage.version | tr -d '\r'); now do the CLAUDE.md mobile-data steps"
}

# return <run>: the host-attended end of a mainline run (#232). doha_return.sh
# -tobootloader wipes userdata (marker, lock) and reboots to the bootloader;
# the 7.4 kernel writes f2fs superblocks back during a plain reboot, so the
# HOST then runs `fastboot erase userdata` + `fastboot reboot` itself (what
# do_back does). Needs root adb on the running mainline image. Timeouts
# (RET_FB_TIMEOUT 300 s to fastboot, RET_BOOT_TIMEOUT 420 s to LineageOS adb)
# print "stuck, owner needed" and exit 3 (also when doha_return.sh's shell
# ended and the phone is still in Android RET_GRACE 60 s later); not the
# mainline image or no root: exit 4; adb not answering: exit 5 (both before
# anything runs on the phone); slot not A or erase failed: exit 1. Writes no misc and
# flashes nothing. The unattended timer path (doha_timeout.sh -> doha_return.sh
# with a plain reboot) is not fixed by this and may still hang LineageOS.
do_return() {
	local run=$1 L t_fb=${RET_FB_TIMEOUT:-300} t_boot=${RET_BOOT_TIMEOUT:-420} poll=${RET_POLL:-2} end dev uid gone=
	valid_run "$run"
	L=$LOGS/$run
	mkdir -p "$L"
	# Which image runs, before anything else: on LineageOS (24.0 test builds
	# give root too) doha_return.sh doesn't exist and the wait below used to
	# run its full 300 s. No answer at all is adb loss, not "no root" (#232).
	dev=$(adb -s $S shell getprop ro.product.device 2> /dev/null | tr -d '\r')
	[ -n "$dev" ] || { echo "return: adb doesn't answer (state '$(state)'): adb lost, nothing done" >&2; return 5; }
	[ "$dev" = amogus_doha_mainline ] ||
		{ echo "return: the running image is '$dev', not the mainline product: refusing (doha_return.sh exists only there; from LineageOS use test-boot.sh back)" >&2; return 4; }
	adb -s $S root > /dev/null 2>&1; sleep "$poll"
	# adbd restarts as root: give it RET_ROOT_WAIT (15 s) to answer again
	end=$((SECONDS + ${RET_ROOT_WAIT:-15}))
	until uid=$(adb -s $S shell id -u 2> /dev/null | tr -d '\r'); [ -n "$uid" ]; do
		[ $SECONDS -lt $end ] || { echo "return: adb lost after adb root (no answer for ${RET_ROOT_WAIT:-15} s), nothing started on the phone" >&2; return 5; }
		sleep "$poll"
	done
	[ "$uid" = 0 ] ||
		{ echo "return: no root adb on the running image (uid $uid): refusing (doha_return.sh needs root)" >&2; return 4; }
	# -tobootloader ends in setprop sys.powerctl reboot,bootloader: the real
	# bootloader (plain fastboot, where erase works), not fastbootd.
	echo "== return: doha_return.sh $run -tobootloader"
	mark_maybe_wiped "return $run: doha_return.sh wipes /data"
	adb -s $S shell "/vendor/bin/doha_return.sh $run -tobootloader" > "$L/return.out" 2>&1 &
	local rt=$!
	end=$((SECONDS + t_fb))
	# The adb shell ends when the phone reboots. If it ended and the phone is
	# still in Android RET_GRACE (60 s) later, doha_return.sh didn't reboot it:
	# stop there instead of waiting out the whole timeout.
	until fastboot devices 2> /dev/null | tr -d '\r' | awk -v s=$S '$1 == s { f = 1 } END { exit !f }'; do
		[ -n "$gone" ] || kill -0 $rt 2> /dev/null || gone=$SECONDS
		if [ -n "$gone" ] && [ $((SECONDS - gone)) -ge "${RET_GRACE:-60}" ] && [ "$(state)" = device ]; then
			echo "return: doha_return.sh ended but the phone is still in Android after ${RET_GRACE:-60} s; stuck, owner needed. $L/return.out:" >&2
			tail -5 "$L/return.out" >&2; wiped_note; return 3
		fi
		[ $SECONDS -lt $end ] || { kill $rt 2> /dev/null; echo "return: no fastboot after $t_fb s; stuck, owner needed (check lsusb 22b8, re-plug). $L/return.out:" >&2; tail -5 "$L/return.out" >&2; wiped_note; return 3; }
		sleep "$poll"
	done
	kill $rt 2> /dev/null; wait $rt 2> /dev/null
	WIPE_MAYBE=	# the phone rebooted to the bootloader: doha_return.sh finished its wipe
	[ "$(cur_slot)" = a ] || { echo "return: active slot is not A: LineageOS must stay the active slot; refusing to erase or reboot" >&2; wiped_note; return 1; }
	echo "== return: fastboot erase userdata, fastboot reboot (slot A stays active)"
	mark_wiped "return $run: fastboot erase userdata"
	fastboot -s $S erase userdata > "$L/erase.txt" 2>&1 || { echo "return: erase userdata failed (see $L/erase.txt)" >&2; wiped_note; return 1; }
	fastboot -s $S reboot > /dev/null 2>&1
	wait_adb "$t_boot" || { echo "return: LineageOS adb not up after $t_boot s; stuck, owner needed" >&2; wiped_note; return 3; }
	unmark_wiped
	echo "LineageOS: $(adb -s $S shell getprop ro.lineage.version | tr -d '\r')"
	data_verdict | tee "$L/data-verdict.txt"
	local rc=${PIPESTATUS[0]}
	# Explicit last line, so a reader needn't parse PASS/FAIL/UNKNOWN text (#608)
	if [ "$rc" = 0 ]; then echo "data_verdict OK"; else echo "data_verdict FAIL"; fi | tee -a "$L/data-verdict.txt"
	echo "Now the CLAUDE.md mobile-data steps: settings put global device_provisioning_mobile_data 0; svc data disable; with the othersim in, check dumpsys connectivity and rmnet_data* addresses."
	return "$rc"
}

# Guard before any adb or fastboot call, in every mode. The phone may be in
# fastboot (run, back, restart start from there), where doha_guard's `adb
# devices` check can't see it: then accept it from `fastboot devices`, but
# only the test unit, after doha_serial refused everything else.
guard() {
	doha_serial "$S" || exit 2
	doha_guard "$S" 2> /dev/null && return 0
	if fastboot devices 2> /dev/null | tr -d '\r' | awk -v s="$DOHA_S" '$1 == s { f = 1 } END { exit !f }'; then
		export ANDROID_SERIAL=$DOHA_S; return 0
	fi
	doha_guard "$S" || exit 2
}

# check.sh run <runname> [-f]: -f is passed through only when given, so the
# default call stays exactly `check.sh run <runname>`.
do_check() { if [ "${2:-}" = -f ]; then exec "$HERE/check.sh" run "$1" -f; else exec "$HERE/check.sh" run "$1"; fi; }

# Fake phone for the run/restart/boot-fresh/return refusals (#232): state file
# lineage|mainline|fastboot|dead, current slot, failure switches. Every adb
# and fastboot call goes to $p/steps (without "-s <serial>").
selftest_phone() {
	local p o rc pid T=$0 GOOD='androidboot.slot_suffix=_b androidboot.doha.timeout=1800'
	p=$(mktemp -d) || return 1
	doha_watchdog 240
	doha_fake_adb "$p"; mv "$p/bin/adb" "$p/bin/adb.base"
	cat > "$p/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
a=("$@"); [ "$1" = -s ] && a=("${@:3}")
echo "adb ${a[*]}" >> "$d/steps"
case ${a[0]} in
devices) [ -e "$d/devhang" ] && sleep 30; printf 'List of devices attached\r\n'; case $st in lineage|mainline) printf '%s\tdevice\r\n' "$(cat "$d/serial")" ;; esac; printf '\r\n'; exit 0 ;;
reboot) [ "${a[1]:-}" = bootloader ] && echo fastboot > "$d/state"; exit 0 ;;
esac
case $st in lineage|mainline) ;; *) echo "error: no devices/emulators found" >&2; exit 1 ;; esac
case "${a[*]:1}" in
"getprop ro.product.device") [ "$st" = mainline ] && echo amogus_doha_mainline || echo doha; exit 0 ;;
"getprop sys.boot_completed") echo 1; exit 0 ;;
/vendor/bin/doha_return.sh*) exit 0 ;;
"cat /sys/fs/pstore/console-ramoops-0") echo "Restarting system"; exit 0 ;;
esac
exec "$(dirname "$0")/adb.base" "$@"
FAKE
	cat > "$p/bin/fastboot" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
a=("$@"); [ "$1" = -s ] && a=("${@:3}")
echo "fastboot ${a[*]}" >> "$d/steps"
case ${a[0]} in
devices) [ "$st" = fastboot ] && printf '%s\tfastboot\n' "$(cat "$d/serial")"; exit 0 ;;
getvar) echo "current-slot: $(cat "$d/slot" 2> /dev/null || echo a)" >&2; exit 0 ;;
erase) [ -e "$d/eraserr" ] && exit 1; exit 0 ;;
flash) [ -e "$d/flashfail_${a[1]}" ] && exit 1; exit 0 ;;
boot) [ -e "$d/boothang" ] && sleep 3; [ -e "$d/devhang_after" ] && touch "$d/devhang"; [ -e "$d/bootfail" ] && exit 1; cat "$d/bootto" > "$d/state"; exit 0 ;;
reboot) echo lineage > "$d/state"; exit 0 ;;
esac
exit 1
FAKE
	chmod +x "$p/bin/adb" "$p/bin/fastboot"
	mkimg() { mkdir -p "$p/$1"; { printf 'ANDROID!'; head -c 56 /dev/zero; printf '%s' "$2"; head -c 200 /dev/zero; } > "$p/$1/boot.img"
		: > "$p/$1/super_system.img"; : > "$p/$1/super_vendor.img"; }
	mkimg good "$GOOD"
	mkimg notimer 'androidboot.slot_suffix=_b'
	mkimg noslot 'androidboot.doha.timeout=1800'
	mkimg slota 'androidboot.slot_suffix=_a androidboot.doha.timeout=1800'
	mkimg both "$GOOD androidboot.slot_suffix=_a"
	mkimg bx 'androidboot.slot_suffix=_bX androidboot.doha.timeout=1800'
	mkimg nosuper "$GOOD"; rm "$p/nosuper/super_vendor.img"
	# st <state>: reset; tb args...: the real script on the fake phone
	st() { rm -f "$p"/{steps,slot,eraserr,flashfail_*,boothang,bootfail,devhang,devhang_after}; echo "$1" > "$p/state"; echo mainline > "$p/bootto"; rm -rf "$p/logs"; }
	tb() { env -u S -u DOHA_SERIAL -u ANDROID_SERIAL PATH="$p/bin:$PATH" HOME=$p LOGS=$p/logs TB_SETTLE=0 RET_POLL=0.1 RET_FB_TIMEOUT=3 RET_GRACE=1 RET_ROOT_WAIT=1 \
		timeout 60 bash "$T" "$@" 2>&1 < /dev/null; }
	# only `devices` calls, nothing that changes the phone
	quiet() { [ -e "$p/steps" ] || { echo 0; return; }; grep -cvE '^(adb|fastboot) devices$' "$p/steps"; }
	has() { [ -e "$p/steps" ] || { echo 0; return; }; grep -c "^$1" "$p/steps"; }
	refused() { # label pattern mode args...
		local l=$1 pat=$2; shift 2; o=$(tb "$@"); rc=$?
		doha_expect "${l}_rc" "$([ "$rc" != 0 ] && echo nz)" nz
		doha_expect "${l}_msg" "$(grep -c -- "$pat" <<< "$o")" 1
		doha_expect "${l}_no_phone_call" "$(quiet)" 0
	}
	# image refusals: run, boot-fresh (from LineageOS), restart (from mainline)
	local m img
	for m in run boot-fresh restart; do
		for img in notimer:'no androidboot.doha.timeout' noslot:'no androidboot.slot_suffix=_b' slota:'no androidboot.slot_suffix=_b' \
			both:'another androidboot.slot_suffix' bx:'no androidboot.slot_suffix=_b' missing:'no readable boot.img'; do
			if [ $m = restart ]; then st mainline; else st lineage; fi
			if [ $m = run ]; then refused "${m}_${img%%:*}" "${img#*:}" run "$p/${img%%:*}" r1 super
			else refused "${m}_${img%%:*}" "${img#*:}" $m "$p/${img%%:*}"; fi
		done
	done
	st lineage; refused run_missing_super 'no readable super_vendor.img' run "$p/nosuper" r1 super
	# run names: refused before any adb call (also no devices)
	local bad
	for bad in 'a;b' 'a b' '' '..' 'x/y'; do
		st lineage; refused "runname_$(printf %s "$bad" | od -An -tx1 | tr -d ' \n')" 'bad run name' run "$p/good" "$bad"
	done
	st mainline; refused return_bad_name 'bad run name' return 'r1;reboot'
	st lineage; refused attended_wrong_mode 'only for run, restart' back --attended
	# serial: the daily-use phone is refused by test-boot.sh itself
	st lineage; o=$(env ANDROID_SERIAL=HIMAXUNIT1 PATH="$p/bin:$PATH" HOME=$p bash "$T" back 2>&1); rc=$?
	doha_expect serial_himax_rc "$rc" 2; doha_expect serial_himax_msg "$(grep -c 'daily-use phone' <<< "$o")" 1
	doha_expect serial_himax_no_call "$(quiet)" 0
	# every mode that could erase or boot it, with the installer's option too (#87 line 12)
	local mode
	for mode in "run $p/good r1 super" 'restart r1' 'return r1' 'back --i-have-the-owners-ok'; do
		# shellcheck disable=SC2086
		st lineage; o=$(env ANDROID_SERIAL=HIMAXUNIT1 PATH="$p/bin:$PATH" HOME=$p bash "$T" $mode 2>&1); rc=$?
		doha_expect "serial_himax_${mode%% *}_refused" "$([ "$rc" != 0 ] && echo nz)" nz
		doha_expect "serial_himax_${mode%% *}_no_call" "$(quiet)" 0
	done
	# slot B active: refused before the erase (run) / before fastboot boot (restart)
	st lineage; echo b > "$p/slot"; o=$(tb run "$p/good" r1 super); rc=$?
	doha_expect run_slot_b_rc "$([ "$rc" != 0 ] && echo nz)" nz; doha_expect run_slot_b_no_erase "$(has 'fastboot erase')" 0
	doha_expect run_slot_b_no_wipe_msg "$(grep -c 'PHONE WIPED' <<< "$o")" 0
	st mainline; echo b > "$p/slot"; o=$(tb restart "$p/good"); rc=$?
	doha_expect restart_slot_b_rc "$([ "$rc" != 0 ] && echo nz)" nz; doha_expect restart_slot_b_no_boot "$(has 'fastboot boot')" 0
	doha_expect restart_slot_b_msg "$(grep -c 'active slot is not A' <<< "$o")" 1
	# --attended takes an image without the timer
	st mainline; o=$(tb restart "$p/notimer" --attended); rc=$?
	doha_expect restart_attended_rc "$rc" 0; doha_expect restart_attended_boot "$(has 'fastboot boot')" 1
	st lineage; o=$(tb run "$p/notimer" r1 --attended); rc=$?
	doha_expect run_attended_rc "$rc" 0; doha_expect run_attended_erase "$(has 'fastboot erase userdata')" 1
	# good run: order getvar, erase, flash system_b, flash vendor_b, boot; never set_active or misc
	st lineage; o=$(tb run "$p/good" r1 super); rc=$?
	doha_expect run_ok_rc "$rc" 0
	doha_expect run_ok_order "$(grep -E '^fastboot (getvar|erase|flash|boot)' "$p/steps" | cut -d' ' -f2,3 | tr '\n' ';')" "getvar current-slot;erase userdata;flash system_b;flash vendor_b;boot $p/good/boot.img;"
	doha_expect run_ok_no_set_active_misc "$(grep -cE 'set_active|misc' "$p/steps")" 0
	doha_expect run_ok_no_wipe_msg "$(grep -c 'PHONE WIPED' <<< "$o")" 0
	# LineageOS came up instead of mainline: exit 5, not 0
	st lineage; echo lineage > "$p/bootto"; o=$(tb run "$p/good" r1 super); rc=$?
	doha_expect run_lineage_fallback_rc "$rc" 5; doha_expect run_lineage_fallback_msg "$(grep -c "FAILED: mainline didn't come up" <<< "$o")" 1
	# after the erase: failures say the phone is wiped and how to recover
	st lineage; touch "$p/bootfail"; o=$(tb run "$p/good" r1 super); rc=$?
	doha_expect run_bootfail_rc "$rc" 1; doha_expect run_bootfail_wiped "$(grep -c 'PHONE WIPED' <<< "$o")" 1
	doha_expect run_bootfail_recover "$(grep -c 'test-boot.sh back' <<< "$o")" 1
	st lineage; touch "$p/flashfail_vendor_b"; o=$(tb run "$p/good" r1 super); rc=$?
	doha_expect run_vendorfail_msg "$(grep -c 'system_b was ALREADY written' <<< "$o")" 1
	doha_expect run_vendorfail_no_boot "$(has 'fastboot boot')" 0
	st lineage; touch "$p/eraserr"; o=$(tb boot-fresh "$p/good"); rc=$?
	doha_expect bootfresh_erasefail_wiped "$(grep -c 'PHONE WIPED' <<< "$o")" 1
	# a signal after the erase: the trap prints the same (INT through doha_int_default)
	local sig code
	for sig in INT:130 TERM:143 HUP:129; do
		st lineage; touch "$p/boothang"
		env -u S -u DOHA_SERIAL -u ANDROID_SERIAL PATH="$p/bin:$PATH" HOME=$p LOGS=$p/logs TB_SETTLE=0 bash "$T" run "$p/good" r1 > "$p/out" 2>&1 < /dev/null &
		pid=$!
		for code in $(seq 50); do grep -q '^fastboot boot' "$p/steps" 2> /dev/null && break; sleep 0.1; done
		kill -"${sig%%:*}" $pid; wait $pid; rc=$?
		doha_expect "signal_${sig%%:*}_rc" "$rc" "${sig#*:}"; doha_expect "signal_${sig%%:*}_wiped" "$(grep -c 'PHONE WIPED' "$p/out")" 1
	done
	# a signal during a long wait (adb never answers, 30 s per poll; the 900 s wait
	# in run): the trap must fire within ~2 s, not after the wait (#232 773b)
	local t0 el
	for sig in INT:130 TERM:143 HUP:129; do
		st lineage; touch "$p/devhang_after"; echo dead > "$p/bootto"
		env -u S -u DOHA_SERIAL -u ANDROID_SERIAL PATH="$p/bin:$PATH" HOME=$p LOGS=$p/logs TB_SETTLE=0 bash "$T" run "$p/good" r1 > "$p/out" 2>&1 < /dev/null &
		pid=$!
		for code in $(seq 100); do [ -e "$p/devhang" ] && break; sleep 0.1; done
		sleep 1; t0=$SECONDS; kill -"${sig%%:*}" $pid; wait $pid; rc=$?; el=$((SECONDS - t0))
		doha_expect "longwait_${sig%%:*}_rc" "$rc" "${sig#*:}"
		doha_expect "longwait_${sig%%:*}_msg" "$(grep -c "interrupted (${sig%%:*})" "$p/out")" 1
		doha_expect "longwait_${sig%%:*}_wiped" "$(grep -c 'PHONE WIPED' "$p/out")" 1
		doha_expect "longwait_${sig%%:*}_fast" "$([ "$el" -le 2 ] && echo ok)" ok
		doha_expect "longwait_${sig%%:*}_no_leftover" "$(pgrep -f "$p/bin" | wc -l)" 0
	done
	# return: on LineageOS refused at once (exit 4); adb lost (exit 5); no root (4)
	st lineage; o=$(tb return r1); rc=$?
	doha_expect return_on_lineage_rc "$rc" 4; doha_expect return_on_lineage_no_start "$(has 'adb shell /vendor/bin/doha_return.sh')" 0
	doha_expect return_on_lineage_no_root "$(has 'adb root')" 0
	st dead; o=$(tb return r1); rc=$?
	doha_expect return_unattached_rc "$rc" 2  # guard: the test unit isn't attached at all
	# adb lost after the guard: do_return itself says so (exit 5), not "no root"
	o=$(PATH="$p/bin:$PATH" HOME=$p LOGS=$p/logs bash -c 'S=TESTUNIT01; TB_SOURCE_ONLY=1 . "$0"; do_return r1' "$T" 2>&1); rc=$?
	doha_expect return_adb_lost_rc "$rc" 5; doha_expect return_adb_lost_msg "$(grep -c 'adb lost' <<< "$o")" 1
	doha_expect return_adb_lost_no_root_msg "$(grep -c 'no root' <<< "$o")" 0
	st mainline; echo 2000 > "$p/uid"; o=$(tb return r1); rc=$?; rm -f "$p/uid"
	doha_expect return_noroot_rc "$rc" 4; doha_expect return_noroot_msg "$(grep -c 'no root adb' <<< "$o")" 1
	# doha_return.sh's shell ends but the phone stays in Android: exit 3 after RET_GRACE, no erase
	st mainline; o=$(tb return r1); rc=$?
	doha_expect return_stays_rc "$rc" 3; doha_expect return_stays_msg "$(grep -c 'still in Android' <<< "$o")" 1
	doha_expect return_stays_no_erase "$(has 'fastboot erase')" 0
	doha_expect return_stays_may_be_wiped "$(grep -c 'may be wiped' <<< "$o")" 1
	doha_expect return_stays_not_erased_claim "$(grep -c '/data is erased' <<< "$o")" 0
	rm -rf "$p"
}

selftest_all() {
	local t o rc; DOHA_PASS=0 DOHA_FAIL=0
	doha_refusal_case test-boot.sh "$0" check selftestrun
	doha_refusal_case test-boot.sh "$0" back
	t=$(mktemp -d) || return 1
	doha_fake_adb "$t"
	for tool in fastboot; do printf '#!/bin/bash\n[ "$1" = devices ] && exit 0\nexit 1\n' > "$t/bin/$tool"; chmod +x "$t/bin/$tool"; done
	run_vd() { PATH=$t/bin:$PATH HOME=$t S= bash -c 'S=TESTUNIT01; TB_SOURCE_ONLY=1 . "$0"; data_verdict' "$0" 2>&1; }
	o=$(run_vd); rc=$?; doha_expect verdict_off_rc "$rc" 0; doha_expect verdict_off_text "$(grep -c '^PASS' <<< "$o")" 1
	touch "$t/conn" "$t/v6" "$t/sticky"
	o=$(run_vd); rc=$?; doha_expect verdict_v6_only_on_rc "$rc" 1; doha_expect verdict_v6_only_on_text "$(grep -c '^FAIL' <<< "$o")" 1
	rm "$t/conn" "$t/v6" "$t/sticky"; touch "$t/dumpfail"
	o=$(run_vd); rc=$?; doha_expect verdict_unknown_rc "$rc" 1; doha_expect verdict_unknown_text "$(grep -c '^UNKNOWN' <<< "$o")" 1
	echo ABSENT > "$t/simstate"
	o=$(run_vd); rc=$?; doha_expect verdict_unknown_no_sim_rc "$rc" 0
	# check passes -f through to check.sh, and only when given
	mkdir -p "$t/h"; printf '#!/bin/bash\necho "check.sh $*"\n' > "$t/h/check.sh"; chmod +x "$t/h/check.sh"
	run_ck() { bash -c 'TB_SOURCE_ONLY=1 . "$0"; HERE=$1; shift; do_check "$@"' "$0" "$t/h" "$@" 2>&1; }
	doha_expect check_default "$(run_ck r1)" "check.sh run r1"
	doha_expect check_force "$(run_ck r1 -f)" "check.sh run r1 -f"
	# wifi: the script's exit status is test-boot's own (0/1/3/4), a refusal on the host is 2
	mkdir -p "$t/h/logs"; : > "$t/h/wifi-check.sh"; : > "$t/h/wifi-guard.sh"
	run_wf() { echo "$1" > "$t/wifirc"; PATH=$t/bin:$PATH HOME=$t bash -c 'S=$1; TB_SOURCE_ONLY=1 . "$0"; HERE=$2; LOGS=$3; is_mainline() { true; }; wait_adb() { true; }; do_wifi wfrun 1' "$0" "$S_WF" "$t/h" "$t/h/logs" 2>&1; }
	S_WF=TESTUNIT01; for rc in 0 1 3 4; do o=$(run_wf $rc); doha_expect "wifi_rc_$rc" "$?" "$rc"; doha_expect "wifi_rc_${rc}_printed" "$(grep -c "wifi-check.sh exit $rc " <<< "$o")" 1; done
	# the phone-side outer timeout (124/137) hides the script's own 4: NOT RESTORED in the output wins, over 124, 1 and 3 alike
	touch "$t/wifinr"; for rc in 124 137 1 3 0; do o=$(run_wf $rc); doha_expect "wifi_nr_rc_$rc" "$?" 4; doha_expect "wifi_nr_rc_${rc}_printed" "$(grep -c "wifi-check.sh exit 4 " <<< "$o")" 1; done
	rm "$t/wifinr"; o=$(run_wf 124); doha_expect wifi_124_without_nr_stays "$?" 124
	S_WF=adb-TESTUNIT01-x4Yz._adb-tls-connect._tcp; o=$(run_wf 0); doha_expect wifi_wireless_refused_rc "$?" 2; doha_expect wifi_wireless_refused_msg "$(grep -c REFUSED <<< "$o")" 1
	S_WF=192.0.2.7:5555; o=$(run_wf 0); doha_expect wifi_tcp_refused_rc "$?" 2
	# sim_guard (#229): returns 0 only when no costly data can happen
	run_sg() { PATH=$t/bin:$PATH HOME=$t TB_SETTLE=0 bash -c 'S=TESTUNIT01; TB_SOURCE_ONLY=1 . "$0"; sim_guard' "$0" 2>&1; }
	sg() { # label rc-wanted [file=value...]; fresh fake state each time
		local l=$1 want=$2 kv; shift 2
		rm -f "$t"/{uid,persist,simstate}; echo DataSIM > "$t/op"
		for kv in "$@"; do echo "${kv#*=}" > "$t/${kv%%=*}"; done
		o=$(run_sg); rc=$?; doha_expect "sg_${l}_rc" "$rc" "$want"
	}
	sg datasim_root 0 simstate=LOADED persist=0
	doha_expect sg_datasim_root_keeps_0 "$(cat "$t/persist")" 0
	doha_expect sg_datasim_prints_persist "$(grep -c 'open.data=0' <<< "$o")" 1
	sg datasim_root_one 0 simstate=LOADED persist=1
	doha_expect sg_datasim_root_keeps_1 "$(cat "$t/persist")" 1
	sg othersim_root 0 simstate=LOADED op=othersim persist=1
	doha_expect sg_othersim_sets_0 "$(cat "$t/persist")" 0
	doha_expect sg_othersim_prints_was "$(grep -c "was '1'" <<< "$o")" 1
	sg othersim_noroot 1 simstate=LOADED op=othersim uid=2000 persist=1
	doha_expect sg_othersim_noroot_msg "$(grep -c 'FAILED: adb is not root' <<< "$o")" 1
	sg unknown_op_noroot 1 simstate=LOADED op= uid=2000
	sg datasim_noroot 0 simstate=LOADED uid=2000
	sg nosim_noroot 0 simstate=ABSENT op= uid=2000
	sg nosim_dual_noroot 0 simstate=ABSENT,ABSENT op= uid=2000
	sg dual_one_sim_noroot 1 simstate=ABSENT,LOADED op=othersim uid=2000
	sg setprop_fails 1 simstate=LOADED op=othersim persist=1 nosetprop=1
	rm -f "$t/nosetprop"
	# pstore pull and CFI verdict (#364)
	mkdir -p "$t/ps"; touch "$t/ps/.keep"
	cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
[ "$1" = -s ] && shift 2
f=${3#/sys/fs/pstore/}; [ "$1 $2" = "shell cat" ] || exit 0
[ -e "$(dirname "$0")/../ps/$f" ] && { cat "$(dirname "$0")/../ps/$f"; exit 0; }
echo "cat: $3: No such file or directory" >&2; exit 1
FAKE
	chmod +x "$t/bin/adb"
	run_ps() { rm -rf "$t/L"; mkdir -p "$t/L"; PATH=$t/bin:$PATH bash -c 'S=TESTUNIT01; TB_SOURCE_ONLY=1 . "$0"; pull_pstore "$1"; cfi_verdict "$1"' "$0" "$t/L" 2>&1; }
	rm -f "$t/ps"/*; o=$(run_ps); doha_expect pstore_none_verdict "$(grep -c 'CFI verdict: UNKNOWN' <<< "$o")" 1
	echo "Restarting system" > "$t/ps/console-ramoops-0"; echo "boot ok" > "$t/ps/dmesg-ramoops-0"
	o=$(run_ps); doha_expect pstore_clean_verdict "$(grep -c 'CFI verdict: none' <<< "$o")" 1
	echo "CFI failure at foo+0x4/0x8 (target: bar+0x0/0x10; expected type: 0x1)" > "$t/ps/dmesg-ramoops-1"
	o=$(run_ps); doha_expect pstore_cfi_found "$(grep -c 'CFI verdict: CFI FAILURE x1' <<< "$o")" 1
	doha_expect pstore_two_dmesg_pulled "$(ls "$t/L"/dmesg-ramoops-*.txt | wc -l)" 2
	doha_expect pstore_console_pulled "$([ -s "$t/L/console-ramoops-0.txt" ] && echo y)" y
	rm -rf "$t"
	selftest_phone
	doha_summary "test-boot.sh selftest"
}
[ "${TB_SOURCE_ONLY:-}" = 1 ] && return 0
# INT/HUP may be ignored when started in the background (agents, nohup):
# re-exec with them at their default so the wipe trap can catch them.
doha_int_default "$@"
[ "${1:-}" = selftest ] && { selftest_all; exit $?; }

# --attended (run, restart, boot-fresh only): accept an image without the
# bring-up timer, for a boot the owner watches. Taken out of the arguments.
ATT=0 args=()
for a in "$@"; do if [ "$a" = --attended ]; then ATT=1; else args+=("$a"); fi; done
set -- "${args[@]}"
case $ATT:${1:-} in 1:run|1:restart|1:boot-fresh|0:*) ;; *) die "--attended is only for run, restart and boot-fresh" ;; esac
# Run names are checked before the guard: no adb call with a bad one.
case ${1:-} in
run) [ $# -ge 3 ] && valid_run "$3" ;;
watch|input|gpu|bt|modem|wifi|audio|audioinit|check|return) [ $# -ge 2 ] && valid_run "$2" ;;
compare) [ $# -ge 3 ] && valid_run "$2" && valid_run "$3" ;;
esac
guard

case ${1:-} in
run) [ $# -ge 3 ] || die "usage: $0 run <imagedir> <runname> [super] [--attended]"; do_run "$2" "$3" "${4:-}" "$ATT"; exit $? ;;
watch) [ $# -ge 2 ] || die "usage: $0 watch <runname> [minutes]"; do_watch "$2" "${3:-}" ;;
input) [ $# -ge 2 ] || die "usage: $0 input <runname>"; do_input "$2" ;;
gpu) [ $# -ge 2 ] || die "usage: $0 gpu <runname>"; do_gpu "$2" ;;
bt) [ $# -ge 2 ] || die "usage: $0 bt <runname>"; do_bt "$2" ;;
modem) [ $# -ge 2 ] || die "usage: $0 modem <runname>"; do_modem "$2" ;;
wifi) [ $# -ge 2 ] || die "usage: $0 wifi <runname> [cycles]"; do_wifi "$2" "${3:-}"; exit $? ;;
audio) [ $# -ge 2 ] || die "usage: $0 audio <runname>"; do_audio "$2" ;;
audioinit) [ $# -ge 2 ] || die "usage: $0 audioinit <runname>"; do_audioinit "$2" ;;
check) [ $# -ge 2 ] || die "usage: $0 check <runname> [-f]"; do_check "$2" "${3:-}" ;;
compare) [ $# -ge 3 ] || die "usage: $0 compare <runname-a> <runname-b> [-v]"; exec "$HERE/check.sh" compare "$2" "$3" "${4:-}" ;;
restart) [ $# -ge 2 ] || die "usage: $0 restart <imagedir> [--attended]"; do_restart "$2" "$ATT" ;;
boot-fresh) [ $# -ge 2 ] || die "usage: $0 boot-fresh <imagedir> [--attended]"; do_boot_fresh "$2" "$ATT" ;;
sim-guard) do_simguard ;;
back) do_back ;;
return) [ $# -ge 2 ] || die "usage: $0 return <runname>"; do_return "$2"; exit $? ;;
*) echo "usage: $0 run <imagedir> <runname> [super] [--attended] | watch <runname> [minutes] | input <runname> | gpu <runname> | bt <runname> | modem <runname> | wifi <runname> [cycles] | audio <runname> | audioinit <runname> | check <runname> [-f] | compare <a> <b> [-v] | restart <imagedir> [--attended] | boot-fresh <imagedir> [--attended] | sim-guard | back | return <runname>"; exit 2 ;;
esac
