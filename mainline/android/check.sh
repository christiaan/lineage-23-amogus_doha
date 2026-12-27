#!/bin/bash
# Regression check of a booted mainline Android image on the test unit
# (doha_android#362; docs/mainline/ANDROID-USERSPACE.md section 13,
# "Regression check"). Read-only apart from one Bluetooth off/on cycle:
# no reboot, no screen input, no sound, no mobile data or calls, no RTC
# wakealarm (the bring-up timer owns it), no network configured.
#
# Usage: mainline/android/check.sh run <runname> [-f]   (-f: overwrite a run)
#        mainline/android/check.sh f2fs-cp <dmesg|logcat file>  (the f2fs_checkpoint item on a saved log, e.g. from recovery)
#        mainline/android/check.sh compare <runname-a> <runname-b> [-v]
# (test-boot.sh check|compare call this.)
# run:  one line per item, "PASS|FAIL|SKIP item: detail"; saves them to
#       $LOGS/<runname>/check.txt and the machine-readable check.tsv
#       (item, result, detail; tab separated). Exit status 1 if any FAIL.
# compare: items whose result differs between two runs (-v: also those
#       whose detail differs; counts change from run to run).
# Env: CHECK_EXPECT_CAMERAS=<n> forces the cameras item to expect n devices.
# Every adb shell call runs under timeout (30 s; 60 s for dumpsys/logcat).
# Never prints an SSID, a MAC address or the IMEI. The wifi item without a
# configured network only scans (no connect, no toggle) and keeps a count.
#
# Expected values come from the docs, cited per item below. Written at
# the desk (#362), then run on the test unit (run p1223k-1, 2026-12-22):
# touch and modem_fw PASS there, so their parses are verified. Items
# still marked "unverified" parse output no run has shown yet.
set -u
S=${S:-TESTUNIT01}
LOGS=${LOGS:-$HOME/doha/mainline/logs}
# Serial guard (only the test unit <test-unit> is driven): lib/doha-test.sh.
. "$(dirname "$0")/lib/doha-test.sh"

die() { echo "check.sh: $*" >&2; exit 2; }

do_compare() { # a b [-v]
	local a=$LOGS/$1/check.tsv b=$LOGS/$2/check.tsv v=${3:-}
	[ -s "$a" ] || die "$a is missing or empty"
	[ -s "$b" ] || die "$b is missing or empty"
	awk -F'\t' -v A="$1" -v B="$2" -v V="$v" '
		FILENAME == ARGV[1] { ra[$1] = $2; da[$1] = $3; if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } next }
		{ rb[$1] = $2; db[$1] = $3; if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } }
		END {
			printf "%-22s %-8s %-8s\n", "item", A, B
			for (i = 1; i <= n; i++) {
				k = order[i]; x = (k in ra) ? ra[k] : "-"; y = (k in rb) ? rb[k] : "-"
				if (x != y) { changed++; printf "%-22s %-8s %-8s  <- changed\n", k, x, y; if (V == "-v") print "    a: " da[k] "\n    b: " db[k] }
				else if (V == "-v" && da[k] != db[k]) printf "%-22s %-8s (detail) a: %s | b: %s\n", k, x, da[k], db[k]
			}
			if (!changed) print "no item changed its result"
		}' "$a" "$b"
}

# keystore_verdict <pm output>: "PASS|FAIL detail" for the hardware_keystore
# item. `pm has-feature NAME VERSION` prints true or false; anything else
# (error text, empty) is a FAIL too, never a silent pass.
keystore_verdict() {
	case $1 in
	true) echo "PASS android.hardware.hardware_keystore >= 500 present" ;;
	false) echo "FAIL android.hardware.hardware_keystore 500 missing (pm has-feature false)" ;;
	*) echo "FAIL pm has-feature gave '$(head -c 80 <<< "$1")' (expected true|false)" ;;
	esac
}

# strongbox_verdict <pm output>: "RESULT detail" for the informational
# strongbox_keystore item. The product has no secure element and must not
# ship android.hardware.strongbox_keystore, so false is the expected
# answer (PASS). true is a WARN, not a FAIL: it reports that the feature
# claim is there, it does not break the image. Anything else is a WARN too
# (the answer is unknown), never a silent pass.
strongbox_verdict() {
	case $1 in
	false) echo "PASS android.hardware.strongbox_keystore absent (expected: no secure element)" ;;
	true) echo "WARN android.hardware.strongbox_keystore is declared but the phone has no StrongBox (the product must not ship it)" ;;
	*) echo "WARN pm has-feature gave '$(head -c 80 <<< "$1")' (expected true|false), StrongBox state unknown" ;;
	esac
}

# wifi_scan_verdict <wlan0 present 1|0> <cmd wifi status text> <list-scan-results text>:
# "RESULT detail" for the no-credentials half of the wifi item (backlog
# 572): a dead WCN3990 must not pass just because no network is
# configured. An AP is a line with a BSSID; only the count is kept, never
# a BSSID or SSID. Unverified: the exact `cmd wifi status` wording
# ("Wifi is enabled|disabled") and the list-scan-results layout (header
# line, then one line per AP starting with the BSSID): format checked on
# LineageOS 24 (same framework), 2026-12-22; first mainline run pending.
wifi_scan_verdict() {
	local n
	if [ "$1" != 1 ]; then echo "FAIL no wlan0 interface"; return; fi
	if grep -qi 'wifi is disabled' <<< "$2"; then echo "WARN Wi-Fi is disabled (not toggled by the check), no scan done"; return; fi
	if ! grep -qi 'wifi is enabled' <<< "$2"; then echo "FAIL cmd wifi status gave no 'Wifi is enabled' ($(head -c 60 <<< "$2" | tr '\n' ' ' | sed -E 's/"[^"]*"/"<ssid>"/g'))"; return; fi
	n=$(grep -cE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' <<< "$3")
	if [ "${n:-0}" -ge 1 ]; then echo "PASS $n APs seen, not connected"
	else echo "FAIL wlan0 up and Wi-Fi enabled but the scan saw 0 APs"; fi
}

# f2fs_cp_verdict <dmesg text>: "FAIL detail" when /data has a valid f2fs
# superblock but no valid checkpoint (doha_android#87, backlog 558; seen
# in p1223g-1 recovery: "Failed to get valid F2FS checkpoint", then
# "__mount(...userdata,/data,f2fs)=-1: Structure needs cleaning", boot
# stops at mount_all --late; docs/mainline/SLEEP.md "Recovery after a
# lost phone"). A wiped partition ("Invalid f2fs superblock") is not this:
# the image formats it by itself. Only prints a hint, never acts.
f2fs_cp_verdict() {
	if grep -q 'F2FS-fs.*Failed to get valid F2FS checkpoint' <<< "$1" && grep -q 'userdata.*f2fs)=-1: Structure needs cleaning' <<< "$1"; then
		echo "FAIL userdata has a valid superblock but no valid checkpoint: fastboot erase userdata, then reboot (not done automatically)"
	else echo "PASS no f2fs checkpoint failure on userdata"; fi
}

# thermal_hal_verdict <dumpsys android.hardware.thermal.IThermal/default text>:
# "RESULT detail" for the thermal_hal item (#232, backlog 631; docs/mainline/
# THERMAL.md "Test plan"). The read-only HAL (qcom-open-daemons
# daemons/thermal-hal) dumps one line per entry, "<name> type=<n> <value> C
# <severity> ...": the 15 tsens zones need 15 lines (the battery is a 16th).
# Unverified: no image has carried the HAL yet. dumpsys of a service that
# isn't registered prints "Can't find service", which is a FAIL.
thermal_hal_verdict() {
	local n
	n=$(grep -cE '^[a-z0-9]+ +type=-?[0-9]+ +-?[0-9.]+ C ' <<< "$1")
	if [ "${n:-0}" -ge 15 ]; then echo "PASS IThermal/default reports $n entries"
	else echo "FAIL IThermal/default gave $n entries, expected >= 15 ($(head -c 60 <<< "$1" | tr '\n' ' '))"; fi
}

do_check() {
	local run=$1 force=${2:-}
	doha_rec_open "$run" "$force" || die "$DOHA_REC_ERR"
	local TSV=$DOHA_TSV TXT=$DOHA_TXT
	# A: adb shell under timeout ($AT s, default 30); prints the output
	# without CRs and returns adb's own exit status (124 on timeout).
	A() {
		local o rc
		o=$(timeout -k 2 "${AT:-30}" adb -s "$S" shell "$@" 2>&1); rc=$?
		if [ -n "$o" ]; then printf '%s\n' "$o" | tr -d '\r'; fi
		return $rc
	}
	rec() { doha_rec "$@"; }   # item result detail (lib/doha-test.sh)

	adb devices | grep -q "^$S[[:space:]]*device" || die "phone $S not in adb"
	[ "$(A getprop ro.product.device)" = amogus_doha_mainline ] || die "the mainline product isn't running"
	# Root for dmesg and the full logcat; a failed root only makes items
	# SKIP/FAIL below, it never reboots anything.
	# NB: `adb root` restarts adbd, so the connection drops for a few
	# seconds; wait for it to come back, and die if it doesn't.
	timeout -k 2 30 adb -s "$S" root > /dev/null 2>&1
	sleep 3
	timeout -k 2 60 adb -s "$S" wait-for-device || die "adbd did not come back after adb root"
	local w
	for w in 1 2 3 4 5 6 7 8 9 10; do A true > /dev/null && break; sleep 2; done
	A true > /dev/null || die "adbd does not answer after adb root"
	local root=0
	[ "$(A id -u)" = 0 ] && root=1

	# CLAUDE.md: mobile data stays off; this only reads state.
	local t0 ts0 ss0 v

	# 1. boot completed (the same property test-boot.sh watch prints)
	# A first boot after a wipe reaches adb ~15 s before boot_completed
	# (#236), so wait for it (bounded) instead of failing at once.
	# Deadline by wall clock, short adb timeouts: a half-offline device must
	# not stretch the 180 s wait (each A call could otherwise take 30 s).
	local dl=$(( $(date +%s) + 180 ))
	v=$(AT=5 A getprop sys.boot_completed)
	while [ "$v" != 1 ] && [ "$(date +%s)" -lt "$dl" ]; do sleep 2; v=$(AT=5 A getprop sys.boot_completed); done
	if [ "$v" = 1 ]; then rec boot_completed PASS "sys.boot_completed=1, uptime $(A cat /proc/uptime | { read -r up _; echo "${up%%.*}"; })s"
	else rec boot_completed FAIL "sys.boot_completed='$v'"; fi

	# 2. system_server stability, first half: its pid now; compared at the end
	t0=$(date +%s)
	ts0=$(A "date '+%m-%d %H:%M:%S.000'")  # device clock, for logcat -T
	ss0=$(A pidof system_server)

	# 3. kernel log: no oops, BUG, panic or GPU hang/fault (the GPU
	# faults show as msm error lines, gpu.txt in test-boot.sh gpu). Plain
	# WARNINGs are only counted in the detail. 'oops' must be a whole word:
	# the line "printk: legacy console [ramoops-1] enabled" is a known
	# false positive of a bare /oops/ match.
	if [ "$root" = 1 ]; then
		local dm; dm=$(AT=60 A dmesg)
		v=$(grep -Ei '\boops\b|\bBUG:|kernel BUG at|Unable to handle kernel|Kernel panic|Internal error|hangcheck|GPU (hang|fault)|gpu fault|\[drm:[a-z_0-9]*gpu[a-z_0-9]*\].*\*ERROR\*|\*ERROR\* .*(hang|fault)|a6xx.*(hang|fault)' <<< "$dm" | grep -v 'avc:' | head -3)
		if [ -z "$v" ]; then rec dmesg_clean PASS "no oops/BUG/panic/GPU hang; $(grep -c 'WARNING:' <<< "$dm") WARNING lines"
		else rec dmesg_clean FAIL "$(head -1 <<< "$v" | cut -c1-160)"; fi
	else
		rec dmesg_clean SKIP "adb root refused, dmesg restricted"
	fi

	# 3b. /data checkpoint (see f2fs_cp_verdict)
	if [ "$root" = 1 ]; then
		v=$(f2fs_cp_verdict "$dm"); rec f2fs_checkpoint "${v%% *}" "${v#* }"
	else rec f2fs_checkpoint SKIP "adb root refused, dmesg restricted"; fi

	# 4. display probed: a connected DSI connector and a display in the
	# framework (panel select, docs/mainline/PANEL-SELECT.md; the panel
	# differs per unit so only "connected" is checked, not its name).
	local conn disp
	conn=$(A 'for c in /sys/class/drm/card*-DSI-*; do echo "$(basename $c) $(cat $c/status)"; done' | grep -c ' connected')
	disp=$(AT=60 A dumpsys display | grep -c 'DisplayDeviceInfo')
	if [ "${conn:-0}" -ge 1 ] && [ "${disp:-0}" -ge 1 ]; then rec display PASS "$conn DSI connector connected, $disp framework display(s)"
	else rec display FAIL "DSI connected=$conn framework displays=$disp"; fi

	# 5. touch probed: an input device of a doha touch controller
	# (FocalTech FT8719 or Himax HX83112A, docs/mainline/TOUCH.md) with
	# multitouch axes. Verified on p1223k-1 (2026-12-22): PASS there needed
	# the name line and the getevent -p axis count >= 1.
	local inp mt
	inp=$(A cat /proc/bus/input/devices | grep -E '^N:' | grep -Ei 'ft8719|hx83112a|focaltech|himax' | head -1)
	# only the touch device's own block of `getevent -p` counts (other
	# input devices, e.g. a stylus or the power key, aren't touch axes)
	mt=$(A getevent -p | awk 'tolower($0) ~ /^add device/ { p = 0 }
		tolower($0) ~ /name:.*(ft8719|hx83112a|focaltech|himax)/ { p = 1 }
		p && /ABS_MT_POSITION_X|0035 / { c++ } END { print c + 0 }')
	if [ -n "$inp" ] && [ "${mt:-0}" -ge 1 ]; then rec touch PASS "$(sed 's/^N: Name=//' <<< "$inp")"
	else rec touch FAIL "touch device='${inp:-none}' mt-axes=$mt"; fi

	# 6. GLES on freedreno: SurfaceFlinger's renderer line. m5-180b
	# printed "GLES: freedreno, FD610, OpenGL ES 3.2 Mesa 26.1.0-devel"
	# (ANDROID-USERSPACE.md, section on M5 / #180).
	v=$(AT=60 A dumpsys SurfaceFlinger | grep -m1 '^GLES:')
	if grep -qi 'freedreno' <<< "$v"; then rec gles PASS "$v"
	else rec gles FAIL "${v:-no GLES line} (expected freedreno)"; fi

	# 7. Wi-Fi connected, SKIP if no network is configured. Never
	# configures one. Unverified: the format of `cmd wifi list-networks`
	# (one header line, then one line per network). `cmd wifi status`
	# ("connected to") was format-checked on LineageOS 24 (same framework),
	# 2026-12-22, first mainline run pending. The SSID is never kept.
	local nets st i
	nets=$(A cmd wifi list-networks | grep -vciE 'network id|no networks|^$|^Error|Unknown')
	if [ "${nets:-0}" -eq 0 ]; then
		# No network configured: still prove the radio works by a
		# scan (no credentials, no connect, no Wi-Fi toggle).
		local wl=0 sc v
		A ls /sys/class/net/wlan0 > /dev/null && wl=1
		st=$(A cmd wifi status)
		if [ "$wl" = 1 ] && grep -qi 'wifi is enabled' <<< "$st"; then
			A cmd wifi start-scan > /dev/null
			for i in 1 2 3 4 5 6; do sleep 2; sc=$(A cmd wifi list-scan-results); [ "$(grep -cE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' <<< "$sc")" -ge 1 ] && break; done
		fi
		v=$(wifi_scan_verdict "$wl" "$st" "${sc:-}")
		rec wifi "${v%% *}" "${v#* } (no configured network; the check configures none)"
	else
		st=$(A cmd wifi status)
		if grep -qi 'connected to' <<< "$st" && ! grep -qi 'not connected' <<< "$st"; then rec wifi PASS "$nets configured network(s), connected"
		else rec wifi FAIL "$nets configured network(s), not connected: $(head -2 <<< "$st" | sed -E 's/"[^"]*"/"<ssid>"/g' | tr '\n' ' ')"; fi
	fi

	# 8. Bluetooth off/on toggle through the framework, as do_bt and
	# bt-profile-check.sh do (wait-for-state retried: an enable that
	# starts the profile services may take longer than the 4 s timeout).
	# No scan, no pairing; ends in the state it started in (normally ON,
	# LineageOS' default).
	local i ok_off=0 ok_on=0 bt_prev bt_active=1
	bt_prev=$(A settings get global bluetooth_on)
	# Whatever happens (INT, TERM, failure, exit), put Bluetooth back to
	# the state it had before the cycle.
	bt_restore() {
		[ "$bt_active" = 1 ] || return 0
		bt_active=0
		if [ "$bt_prev" = 0 ]; then A cmd bluetooth_manager disable > /dev/null
		else
			A cmd bluetooth_manager enable > /dev/null
			for i in 1 2 3 4; do A cmd bluetooth_manager wait-for-state:STATE_ON > /dev/null && break; done
		fi
	}
	trap bt_restore EXIT
	trap 'bt_restore; trap - EXIT; exit 130' INT TERM
	A cmd bluetooth_manager disable > /dev/null
	for i in 1 2 3; do A cmd bluetooth_manager wait-for-state:STATE_OFF > /dev/null && { ok_off=1; break; }; done
	A cmd bluetooth_manager enable > /dev/null
	for i in 1 2 3 4; do A cmd bluetooth_manager wait-for-state:STATE_ON > /dev/null && { ok_on=1; break; }; done
	# the cycle ends ON; if it was off before, switch it off again
	if [ "$bt_prev" = 0 ]; then A cmd bluetooth_manager disable > /dev/null; fi
	bt_active=0
	trap - EXIT INT TERM
	if [ $ok_off = 1 ] && [ $ok_on = 1 ]; then rec bluetooth_toggle PASS "off and on reached STATE_OFF/STATE_ON"
	else rec bluetooth_toggle FAIL "off reached=$ok_off on reached=$ok_on"; fi

	# 9. modem: firmware side needs no SIM (MODEM.md: remoteproc, rmtfs,
	# tqftpserv); the SIM/radio side is SKIPped without a SIM.
	# Verified on p1223k-1 (2026-12-22): the remoteproc name matched on
	# "mpss|modem" in name or firmware, and the state read "running".
	local rp rmt tq sim
	rp=$(A 'for r in /sys/class/remoteproc/remoteproc*; do echo "$(cat $r/name) $(cat $r/firmware) $(cat $r/state)"; done' | grep -Ei 'mpss|modem' | head -1)
	rmt=$(A pidof rmtfs); tq=$(A pidof tqftpserv)
	if grep -q 'running' <<< "$rp" && [ -n "$rmt" ] && [ -n "$tq" ]; then rec modem_fw PASS "modem remoteproc running, rmtfs and tqftpserv up"
	else rec modem_fw FAIL "remoteproc='${rp:-none}' rmtfs='$rmt' tqftpserv='$tq'"; fi
	sim=$(A getprop gsm.sim.state | cut -d, -f1)
	case $sim in
	ABSENT|'') rec modem_sim SKIP "no SIM (gsm.sim.state='${sim:-unset}'); radio not checked" ;;
	READY|LOADED) rec modem_sim PASS "gsm.sim.state=$sim, radio state $(A getprop gsm.network.type | cut -c1-30)" ;;
	*) rec modem_sim FAIL "gsm.sim.state=$sim" ;;
	esac
	# Safety net, not a feature: nothing in this script enables data.
	# CLAUDE.md's check: no `ni{MOBILE ... CONNECTED` (the word, not
	# DISCONNECTED) in dumpsys connectivity, and no address on any
	# rmnet_data* interface (IPv4 or IPv6; link-local fe80 is ignored,
	# it exists on any up interface).
	local dc
	if dc=$(doha_data_counts); then
		if [ "${dc% *}" -eq 0 ] && [ "${dc#* }" -eq 0 ]; then rec no_mobile_data PASS "no mobile network connected or connecting, no address on rmnet_data*"
		else rec no_mobile_data FAIL "mobile CONNECTED/CONNECTING entries=${dc% *}, rmnet_data addresses=${dc#* }: turn data off (CLAUDE.md)"; fi
	else rec no_mobile_data FAIL "mobile data state unknown (dumpsys or ip addr failed or was empty): treated as on, check by hand (CLAUDE.md)"; fi

	# 10. audio: a sound card is registered and audioserver runs. Plays
	# nothing (audio-check.sh is the playback test, AUDIO.md).
	local cards as
	cards=$(A cat /proc/asound/cards | grep -cE '^ *[0-9]+ ')
	as=$(A pidof audioserver)
	if [ "${cards:-0}" -ge 1 ] && [ -n "$as" ]; then rec audio_card PASS "$cards sound card(s), audioserver up"
	else rec audio_card FAIL "cards=$cards audioserver='$as'"; fi

	# 11. sensors listed by the framework: accelerometer, gyroscope,
	# magnetometer, light and proximity (SENSORS.md section 0: the SSC
	# lists accel, gyro, mag, ambient_light, proximity).
	local sl missing= t
	sl=$(A dumpsys sensorservice)
	for t in accelerometer gyroscope magnetic_field light proximity; do
		grep -qE "type: android\.sensor\.$t\(" <<< "$sl" || missing="$missing $t"
	done
	v=$(grep -c 'type: android\.sensor\.' <<< "$sl")
	if [ -z "$missing" ]; then rec sensors PASS "$v sensors listed, all five basic types present"
	else rec sensors FAIL "$v sensors listed, missing:$missing"; fi

	# 12. cameras: the front camera always (CAMERA.md "2 devices" was
	# with the rear on); the rear main camera only when
	# persist.vendor.doha.camera.rear=1 (doha-camera.sh loads the module
	# with rear=1 then, #347; default off). So expect 1 + rear.
	# CHECK_EXPECT_CAMERAS=<n> overrides the expectation (to show a FAIL
	# on purpose, see ANDROID-USERSPACE.md "Regression check").
	local rear exp
	rear=$(A getprop persist.vendor.doha.camera.rear)
	if [ "$rear" = 1 ]; then exp=2; else exp=1; fi
	exp=${CHECK_EXPECT_CAMERAS:-$exp}
	v=$(A dumpsys media.camera | grep -m1 'Number of camera devices' | grep -oE '[0-9]+$')
	if [ "${v:-none}" = "$exp" ]; then rec cameras PASS "$v camera device(s), expected $exp (persist.vendor.doha.camera.rear='${rear:-unset}')"
	else rec cameras FAIL "camera devices='${v:-none}', expected $exp (persist.vendor.doha.camera.rear='${rear:-unset}')"; fi

	# 12b. hardware keystore feature (#293, backlog 255): the framework
	# lists android.hardware.hardware_keystore at version >= 500.
	v=$(A pm has-feature android.hardware.hardware_keystore 500)
	v=$(keystore_verdict "$v")
	rec hardware_keystore "${v%% *}" "${v#* }"

	# 12b2. StrongBox (#293): informational, reports only. Expected false.
	v=$(strongbox_verdict "$(A pm has-feature android.hardware.strongbox_keystore)")
	rec strongbox_keystore "${v%% *}" "${v#* }"

	# 12c. thermal HAL (#232, backlog 631): IThermal/default is registered
	# and lists the zones. Read-only.
	v=$(thermal_hal_verdict "$(A dumpsys android.hardware.thermal.IThermal/default)")
	rec thermal_hal "${v%% *}" "${v#* }"

	# 13. SELinux (enforcing is the default since #231, SELINUX=permissive
	# opts out; ANDROID-USERSPACE.md section 24). The mode is reported; any
	# denial outside the shell domain (getprop reads, p1220b/p1221c) fails
	# while enforcing. Permissive only counts them.
	local mode avc
	mode=$(A getenforce)
	rec selinux_mode PASS "$mode"
	if [ "$root" = 1 ]; then
		# dmesg and logcat usually show the same denial twice, so the
		# two counts are reported separately, not added.
		local avd avl
		avd=$(AT=60 A dmesg | grep 'avc: *denied' | grep -vc 'scontext=u:r:shell:')
		avl=$(AT=60 A logcat -d -b all | grep 'avc: *denied' | grep -vc 'scontext=u:r:shell:')
		avc="dmesg $avd, logcat $avl, shell domain excluded"
		if [ "$mode" = Enforcing ] && [ "${avd:-0}" -gt 0 -o "${avl:-0}" -gt 0 ]; then rec avc_denials FAIL "denials while enforcing: $avc"
		else rec avc_denials PASS "denials: $avc ($mode)"; fi
	else rec avc_denials SKIP "adb root refused"; fi

	# 2 (second half). system_server: same pid after >= 30 s, and no
	# watchdog kill or crash of it in the logcat.
	local el=$(( $(date +%s) - t0 ))
	[ "$el" -lt 30 ] && sleep $(( 30 - el ))
	local ss1 rs
	ss1=$(A pidof system_server)
	# only lines since the start of this check (-T), not the old buffer
	rs=$(AT=60 A "logcat -d -b all -T '$ts0'" | grep -cE 'WATCHDOG KILLING|Process: system_server|Zygote.*system_server.*(died|exited)')
	if [ -n "$ss0" ] && [ "$ss0" = "$ss1" ] && [ "${rs:-0}" -eq 0 ]; then rec system_server PASS "pid $ss1 unchanged over $(( $(date +%s) - t0 )) s, 0 restart/crash lines in logcat since the check started"
	else rec system_server FAIL "pid '$ss0' -> '$ss1', restart/crash lines in logcat: $rs"; fi

	echo "results in $TXT and $TSV"
	return $DOHA_REC_FAIL
}

# compare on saved run dirs (tests/fixtures/: scrubbed real runs p74a and
# p1222c, plus a synthetic p1222c-mod with a FAIL, a missing and a new item)
# must print exactly what the script printed before the logging moved to
# lib/doha-test.sh: tests/fixtures/golden/ holds that script's output.
selftest_compare() {
	local fx g n out want a b v
	fx=$(dirname "$0")/tests/fixtures
	for g in "$fx"/golden/compare-*.out; do
		n=$(basename "$g" .out); n=${n#compare-}; v=
		case $n in *-v) v=-v; n=${n%-v} ;; esac
		for b in p74a p1222c-mod p1222c; do case $n in *-$b) a=${n%-$b}; break ;; esac; done
		out=$(LOGS=$fx do_compare "$a" "$b" $v 2>&1; echo "rc=$?")
		want=$(cat "$g"; echo "rc=0")
		doha_expect "compare_$n$v" "$out" "$want"
	done
	out=$( (LOGS=$fx do_compare nosuch p74a) 2>&1; echo "rc=$?")
	doha_expect compare_missing "${out##*rc=}" 2
}

selftest_keystore() {
	doha_expect keystore_present "$(keystore_verdict true)" "PASS android.hardware.hardware_keystore >= 500 present"
	doha_expect keystore_missing "$(keystore_verdict false)" "FAIL android.hardware.hardware_keystore 500 missing (pm has-feature false)"
	doha_expect keystore_garbage "$(keystore_verdict '')" "FAIL pm has-feature gave '' (expected true|false)"
}

selftest_strongbox() {
	doha_expect strongbox_absent "$(strongbox_verdict false)" "PASS android.hardware.strongbox_keystore absent (expected: no secure element)"
	doha_expect strongbox_declared "$(strongbox_verdict true | cut -c1-4)" WARN
	doha_expect strongbox_garbage "$(strongbox_verdict '' | cut -c1-4)" WARN
}

selftest_f2fs_cp() {
	local fx; fx=$(dirname "$0")/tests/fixtures/f2fs-cp
	doha_expect f2fs_cp_bad "$(f2fs_cp_verdict "$(cat "$fx/bad-checkpoint.txt")" | cut -d: -f1 | cut -c1-4)" FAIL
	doha_expect f2fs_cp_bad_hint "$(f2fs_cp_verdict "$(cat "$fx/bad-checkpoint.txt")" | grep -c 'fastboot erase userdata, then reboot')" 1
	doha_expect f2fs_cp_wiped "$(f2fs_cp_verdict "$(cat "$fx/wiped-ok.txt")" | cut -c1-4)" PASS
	doha_expect f2fs_cp_empty "$(f2fs_cp_verdict '' | cut -c1-4)" PASS
	# one of the two lines alone is not the signature
	doha_expect f2fs_cp_half "$(f2fs_cp_verdict "$(grep 'Failed to get valid' "$fx/bad-checkpoint.txt")" | cut -c1-4)" PASS
}

selftest_wifi() {
	local ap="BSSID Frequency RSSI Age(sec) SSID Flags
aa:bb:cc:dd:ee:01 2412 -50 1.0 secretname [ESS]
aa:bb:cc:dd:ee:02 5180 -70 1.0 other [ESS]"
	doha_expect wifi_aps "$(wifi_scan_verdict 1 'Wifi is enabled' "$ap")" "PASS 2 APs seen, not connected"
	doha_expect wifi_no_aps "$(wifi_scan_verdict 1 'Wifi is enabled' 'BSSID Frequency RSSI Age(sec) SSID Flags' | cut -c1-4)" FAIL
	doha_expect wifi_empty "$(wifi_scan_verdict 1 'Wifi is enabled' '' | cut -c1-4)" FAIL
	doha_expect wifi_disabled "$(wifi_scan_verdict 1 'Wifi is disabled' '' | cut -c1-4)" WARN
	doha_expect wifi_no_wlan0 "$(wifi_scan_verdict 0 'Wifi is enabled' "$ap" | cut -c1-4)" FAIL
	doha_expect wifi_garbage "$(wifi_scan_verdict 1 'Error: x' "$ap" | cut -c1-4)" FAIL
	doha_expect wifi_no_ssid "$(wifi_scan_verdict 1 'Wifi is enabled' "$ap" | grep -c 'secretname\|aa:bb')" 0
}

selftest_thermal() {
	local ok bad
	ok=$(for i in $(seq 1 15); do printf 'cpu%-6s type=0   36.5 C NONE      thresholds: SEVERE=90\n' "$i"; done; printf 'battery    type=2   27.3 C NONE      thresholds: none\n')
	doha_expect thermal_ok "$(thermal_hal_verdict "$ok")" "PASS IThermal/default reports 16 entries"
	doha_expect thermal_short "$(thermal_hal_verdict "$(head -14 <<< "$ok")" | cut -c1-4)" FAIL
	doha_expect thermal_no_service "$(thermal_hal_verdict "Can't find service: android.hardware.thermal.IThermal/default" | cut -c1-4)" FAIL
	doha_expect thermal_empty "$(thermal_hal_verdict '' | cut -c1-4)" FAIL
}

case ${1:-} in
f2fs-cp) [ $# -ge 2 ] || die "usage: $0 f2fs-cp <dmesg-or-logcat file>"; v=$(f2fs_cp_verdict "$(cat "$2")"); echo "$v"; case $v in FAIL*) exit 1 ;; esac ;;
selftest) doha_refusal_case check.sh "$0" run selftestrun; selftest_compare; selftest_keystore; selftest_strongbox; selftest_f2fs_cp; selftest_wifi; selftest_thermal; doha_summary "check.sh selftest"; exit $? ;;
run) [ $# -ge 2 ] || die "usage: $0 run <runname> [-f]"; doha_guard "$S" || exit 2; S=$DOHA_S; do_check "$2" "${3:-}"; exit $? ;;
compare) [ $# -ge 3 ] || die "usage: $0 compare <runname-a> <runname-b> [-v]"; do_compare "$2" "$3" "${4:-}" ;;
*) die "usage: $0 run <runname> | compare <a> <b> [-v] | f2fs-cp <log> | selftest" ;;
esac
