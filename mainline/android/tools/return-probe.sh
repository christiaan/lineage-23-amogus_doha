#!/bin/bash
# return-probe.sh: one-command phone run for backlog 588 / #232 (p1223l-1).
#   return-probe.sh run <runname>     (test unit only, mainline image booted, adb up)
#   return-probe.sh selftest          (fake adb/fastboot, no phone)
#   return-probe.sh dry               (print the planned steps, touch nothing)
# Why: after doha_return.sh the superblocks of userdata were back on flash
# (p1223j-1, p1223k-1) and LineageOS hung. Which of "a writer after us" and
# "our last writes were lost" holds can only be read from recovery, so the
# run is scripted instead of improvised: it ends doha_return.sh in the
# bootloader (-tobootloader), reboots to recovery without LineageOS ever
# booting over the disk, dumps userdata's first 64 MiB plus the late-marker
# block, prints the verdict, and only then erases userdata and boots LineageOS.
# Steps (every wait is bounded, a timeout names the step and exits 3):
#  1 adb root (doha_return.sh needs root); 2 start `dmesg -w` and
#  `doha_return.sh probe-<run> -tobootloader` over adb, logs in
#  ~/doha/mainline/logs/<run>/; 3 wait for fastboot (else lsusb 22b8 and
#  "stuck, owner needed"); 4 `fastboot reboot recovery`, wait for adb state
#  recovery, adb root; 5 save /metadata listing, recovery.log, pstore; dump
#  userdata 64 MiB (as od, like logs/p1223k-1/recovery/userdata-64M.od) and
#  block 16640 (the marker); refuse to go on if the dump is not 64 MiB;
#  6 verdict; 7 adb reboot bootloader, fastboot erase userdata, fastboot
#  reboot (slot A stays active: no set_active), wait for LineageOS
#  boot_completed, then test-boot.sh's data_verdict (mobile-data steps).
# Nothing is erased before the dump is on disk and 64 MiB long. No flashing
# and no misc write. Exit: 0 ok, 3 timeout, 4 dump refused or no root, 1 other.
HERE=$(cd "$(dirname "$0")" && pwd)
A=$(cd "$HERE/.." && pwd)
T_FB=${PROBE_FB_TIMEOUT:-300}      # doha_return -> fastboot
T_REC=${PROBE_REC_TIMEOUT:-300}    # reboot recovery -> adb state recovery
T_BL=${PROBE_BL_TIMEOUT:-120}      # recovery -> bootloader
T_BOOT=${PROBE_BOOT_TIMEOUT:-420}  # fastboot reboot -> boot_completed
T_ADB=${PROBE_ADB_TIMEOUT:-60}
T_CALL=${PROBE_CALL_TIMEOUT:-60}   # one adb/fastboot call (dd dump and erase: T_LONG)
T_LONG=${PROBE_LONG_TIMEOUT:-300}
POLL=${PROBE_POLL:-2}
MARK_BLOCK=16640
DUMP_BYTES=$((64 * 1024 * 1024))

# test-boot.sh finds lib/ through $0: make it look like itself while sourced
src_tb() { local o=$BASH_ARGV0; BASH_ARGV0=$A/test-boot.sh; TB_SOURCE_ONLY=1 . "$A/test-boot.sh"; BASH_ARGV0=$o; }

# Every adb/fastboot call is bounded (a wedged one would block forever);
# CT=<s> overrides per call. Background clients use `command adb`.
adb() { timeout -k 2 "${CT:-$T_CALL}" adb "$@"; }
fastboot() { timeout -k 2 "${CT:-$T_CALL}" fastboot "$@"; }

PH=start DIR=
stuck() { echo "STUCK at step '$1': timed out after $2 s; stuck, owner needed" >&2; exit 3; }
step() { echo "== $(date +%T) $*"; }

# poll_until SECONDS STEP CMD...: run CMD every $POLL s until it succeeds
poll_until() {
	local n=$1 st=$2 end; shift 2; end=$((SECONDS + n))
	until "$@"; do [ $SECONDS -lt $end ] || return 1; sleep "$POLL"; done
}
in_fastboot() { fastboot devices 2> /dev/null | tr -d '\r' | awk -v s="$S" '$1 == s { f = 1 } END { exit !f }'; }
adb_state() { adb devices 2> /dev/null | tr -d '\r' | awk -v s="$S" '$1 == s { print $2 }'; }
in_state() { [ "$(adb_state)" = "$1" ]; }
is_root() { [ "$(adb -s $S shell id -u 2> /dev/null | tr -d '\r')" = 0 ]; }
# get_root WHAT: `adb root` restarts adbd, so wait for the new one and poll
# is_root itself (the state alone can still match the old, dying adbd).
get_root() {
	adb -s $S root > /dev/null 2>&1
	sleep "$POLL"; adb -s $S wait-for-device > /dev/null 2>&1
	poll_until $T_ADB "$1" is_root
}
# Mobile-data rule: off as soon as adb answers, not only after boot_completed.
data_off() { adb -s $S shell 'settings put global device_provisioning_mobile_data 0 && svc data disable' > /dev/null 2>&1; }
on_signal() { # SIG CODE
	trap - INT TERM HUP
	kill $DM $RT 2> /dev/null
	echo "SIGNAL $1 at step '$PH'. Likely phone state and next step:" >&2
	case $PH in
	start|return) echo "  mainline image running, doha_return.sh may be running or the phone in fastboot (nothing erased). Check 'adb devices' / 'fastboot devices'; logs in ${DIR:-<none yet>}." >&2 ;;
	recovery) echo "  recovery or fastboot before the erase: userdata NOT erased. If in recovery, re-run the dump by hand or 'adb reboot'; logs in $DIR/recovery." >&2 ;;
	erase) echo "  fastboot, userdata may be erased or not (check $DIR/recovery/erase.txt). Next: 'fastboot -s $S reboot' to LineageOS, then run data off ('svc data disable') at once." >&2 ;;
	boot) echo "  userdata erased, phone booting LineageOS with /data unprovisioned: turn mobile data off ('settings put global device_provisioning_mobile_data 0; svc data disable') before anything else; check the SIM first." >&2 ;;
	esac
	exit "$2"
}
booted() { [ "$(adb -s $S shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ]; }
usb_gone() {
	echo "fastboot did not appear. lsusb 22b8 (Motorola):"
	lsusb 2> /dev/null | grep -i 22b8 || echo "  (no 22b8 device on the bus: USB port wedged or phone off; ask the owner to re-plug)"
}

# verdict FILE64M MARKERFILE: prints the verdict line, sets V (sb|zero, mark|nomark)
verdict() {
	local f=$1 m=$2 sb1 sb2
	sb1=$(dd if="$f" bs=1 skip=$((0x400)) count=4 2> /dev/null | od -An -t x1 | tr -d ' \n')
	sb2=$(dd if="$f" bs=1 skip=$((0x1400)) count=4 2> /dev/null | od -An -t x1 | tr -d ' \n')
	SB=zero MK=nomark
	[ "$sb1" = 1020f5f2 ] || [ "$sb2" = 1020f5f2 ] && SB=back
	grep -aq DOHA_RETURN_LATE_MARKER "$m" 2> /dev/null && MK=mark
	case $SB/$MK in
	zero/*) echo "VERDICT: return worked (both f2fs superblocks zero; marker $MK). LineageOS should format /data." ;;
	back/mark) echo "VERDICT: writer after us (superblocks back at 0x400/0x1400 and DOHA_RETURN_LATE_MARKER present: our last write landed, something wrote blocks 0-1 after it)" ;;
	back/nomark) echo "VERDICT: lost writes (superblocks back and the late marker missing: the writes before the reset did not reach flash)" ;;
	esac
}

# userdata path in recovery, tried in order; prints the first block device
UD_SH='for p in /dev/block/by-name/userdata /dev/block/bootdevice/by-name/userdata /dev/block/platform/*/by-name/userdata /dev/block/platform/*/*/by-name/userdata; do [ -b $p ] && { echo $p; exit 0; }; done; exit 1'

probe_run() {
	local run=$1 dir ud
	dir=$(doha_rundir "$run") || exit 1
	local r=$dir/recovery; mkdir -p "$r"
	DIR=$dir PH=start; trap 'on_signal INT 130' INT; trap 'on_signal TERM 143' TERM; trap 'on_signal HUP 129' HUP
	step "log dir $dir"
	get_root "adb root" || { echo "no root adb on the running image: refusing (doha_return.sh needs root)" >&2; exit 4; }
	PH=return

	step "start dmesg -w and doha_return.sh probe-$run -tobootloader"
	date +%T > "$dir/return-start.txt"
	command adb -s $S shell dmesg -w > "$dir/dmesg-return.txt" 2>&1 &
	DM=$!
	command adb -s $S shell "/vendor/bin/doha_return.sh probe-$run -tobootloader" > "$dir/return.out" 2>&1 &
	RT=$!
	step "wait for fastboot (max $T_FB s)"
	poll_until $T_FB "fastboot" in_fastboot || { kill $DM $RT 2> /dev/null; usb_gone; stuck "fastboot after doha_return" $T_FB; }
	kill $DM $RT 2> /dev/null; wait $DM $RT 2> /dev/null
	echo "fastboot up; dmesg lines captured: $(wc -l < "$dir/dmesg-return.txt")"

	step "fastboot reboot recovery"
	PH=recovery
	fastboot -s $S reboot recovery > "$r/fastboot-reboot.txt" 2>&1 ||
		{ echo "fastboot reboot recovery failed (see $r/fastboot-reboot.txt): phone is still in fastboot, nothing dumped, nothing erased" >&2; exit 1; }
	poll_until $T_REC "recovery" in_state recovery || {
		[ "$(adb_state)" = device ] && echo "phone booted Android instead of recovery: it may have run over the disk, the evidence can be gone; nothing erased" >&2
		stuck "adb state recovery" $T_REC; }
	get_root "adb root in recovery" || { echo "no root adb in recovery: nothing dumped, nothing erased (phone stays in recovery)" >&2; exit 4; }

	step "save /metadata, recovery.log, pstore"
	adb -s $S shell 'ls -laR /metadata 2>&1 | head -200' > "$r/metadata-ls.txt" 2>&1
	adb -s $S shell 'cat /tmp/recovery.log 2>&1' > "$r/recovery.log" 2>&1
	adb -s $S shell 'ls -la /sys/fs/pstore 2>&1; for f in /sys/fs/pstore/*; do [ -f "$f" ] && { echo "=== $f"; cat "$f"; }; done 2>&1' > "$r/pstore.txt" 2>&1
	adb -s $S shell 'cat /etc/recovery.fstab /vendor/etc/fstab.* 2>/dev/null | head -80' > "$r/fstab.txt" 2>&1
	grep -aq 'doha_return: wiped the first' "$r/pstore.txt" 2> /dev/null || {
		echo "no 'doha_return: wiped the first' line in the saved pstore ($r/pstore.txt): doha_return.sh did not run to its writes (or the console log was lost), so a verdict would be meaningless. REFUSING to go on; nothing erased, phone stays in recovery" >&2; exit 4; }

	step "dump userdata first 64 MiB and block $MARK_BLOCK"
	ud=$(adb -s $S shell "$UD_SH" 2> /dev/null | tr -d '\r')
	[ -n "$ud" ] || { echo "userdata not found by name in recovery (no by-name link; a fixed mmcblk number could be another partition on another variant): nothing erased" >&2; exit 4; }
	echo "userdata = $ud"
	CT=$T_LONG adb -s $S exec-out "dd if=$ud bs=1048576 count=64 2>/dev/null" > "$r/userdata-64M.bin"
	adb -s $S exec-out "dd if=$ud bs=4096 skip=$MARK_BLOCK count=1 2>/dev/null" > "$r/marker-block.bin"
	local sz; sz=$(stat -c %s "$r/userdata-64M.bin" 2> /dev/null || echo 0)
	if [ "$sz" != "$DUMP_BYTES" ]; then
		echo "dump is $sz bytes, want $DUMP_BYTES: REFUSING to erase userdata (phone stays in recovery)" >&2; exit 4
	fi
	[ "$(stat -c %s "$r/marker-block.bin" 2> /dev/null || echo 0)" = 4096 ] ||
		{ echo "marker block dump is not 4096 bytes: REFUSING to erase userdata" >&2; exit 4; }
	od -A x -t x1 "$r/userdata-64M.bin" > "$r/userdata-64M.od"
	od -A x -t x1z -v "$r/marker-block.bin" | head -4 > "$r/marker-block.txt"
	[ -s "$r/userdata-64M.od" ] || { echo "od output empty: REFUSING to erase" >&2; exit 4; }
	step "verdict"
	verdict "$r/userdata-64M.bin" "$r/marker-block.bin" | tee "$dir/probe-verdict.txt"
	rm -f "$r/userdata-64M.bin"   # the .od holds it (collapsed: zeroes and two superblocks)

	step "adb reboot bootloader, fastboot erase userdata, fastboot reboot"
	PH=erase
	adb -s $S reboot bootloader || { echo "adb reboot bootloader failed: phone stays in recovery, nothing erased" >&2; exit 1; }
	poll_until $T_BL "bootloader" in_fastboot || { usb_gone; stuck "fastboot after recovery" $T_BL; }
	CT=$T_LONG fastboot -s $S erase userdata > "$r/erase.txt" 2>&1 || { echo "erase userdata failed or timed out (see $r/erase.txt): phone is in fastboot, not rebooted; next: fastboot -s $S erase userdata again, or reboot" >&2; exit 1; }
	fastboot -s $S reboot > /dev/null 2>&1 || echo "WARN: fastboot reboot failed: reboot the phone by hand, then turn mobile data off at once" >&2
	PH=boot
	step "mobile data off as soon as adb answers (max $T_BOOT s)"
	if poll_until $T_BOOT "data off" data_off; then echo "mobile data off requested (provisioning data 0, svc data disable)"
	else echo "WARN: could not turn mobile data off: adb never answered within $T_BOOT s. Do it by hand NOW if othersim is in the phone" >&2; fi
	echo "SIM: $(adb -s $S shell getprop gsm.sim.operator.alpha 2> /dev/null | tr -d '\r')"
	step "wait for LineageOS boot_completed (max $T_BOOT s)"
	poll_until $T_BOOT "boot" booted || stuck "LineageOS boot_completed" $T_BOOT
	echo "LineageOS: $(adb -s $S shell getprop ro.lineage.version | tr -d '\r'), slot $(adb -s $S shell getprop ro.boot.slot_suffix | tr -d '\r')"
	trap - INT TERM HUP
	step "mobile-data steps"
	data_verdict | tee "$dir/data-verdict.txt"
	exit "${PIPESTATUS[0]}"
}

selftest_all() {
	local t o rc d; DOHA_PASS=0 DOHA_FAIL=0
	t=$(mktemp -d) || return 1
	src_tb
	doha_fake_adb "$t"; mv "$t/bin/adb" "$t/bin/adb.base"
	cat > "$t/bin/adb" <<'FAKE'
#!/bin/bash
# state machine: android -> (doha_return) fastboot -> recovery -> (reboot bootloader) fastboot -> lineage
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
args=("$@"); [ "$1" = -s ] && args=("${@:3}")
echo "adb ${args[*]}" >> "$d/steps"
case ${args[0]} in
devices)
	case $st in android|lineage) m=device ;; recovery) m=recovery ;; *) m= ;; esac
	printf 'List of devices attached\r\n'; [ -n "$m" ] && printf '%s\t%s\r\n' "$(cat "$d/serial")" "$m"; printf '\r\n'; exit 0 ;;
root) [ -e "$d/rootslow" ] && echo 3 > "$d/rootn"; exit 0 ;;
wait-for-device) exit 0 ;;
reboot) echo fastboot > "$d/state"; exit 0 ;;
exec-out)
	case ${args[*]} in
	*skip=16640*) cat "$d/marker.bin" ;;
	*) cat "$d/ud.bin" ;;
	esac; exit 0 ;;
shell)
	case "${args[*]:1}" in
	"id -u") if [ -e "$d/noroot" ]; then echo 2000
		elif [ -s "$d/rootn" ] && [ "$(cat "$d/rootn")" -gt 0 ]; then echo $(( $(cat "$d/rootn") - 1 )) > "$d/rootn"; echo 2000
		else echo 0; fi; exit 0 ;;
	"settings put global"*) [ -e "$d/nodata" ] && exit 1; exit 0 ;;
	dmesg*) echo "[ 1.0] fake dmesg"; exit 0 ;;
	/vendor/bin/doha_return.sh*) [ -e "$d/nofb" ] || echo fastboot > "$d/state"; echo "ran: ${args[*]:1}"; exit 0 ;;
	"getprop sys.boot_completed") [ "$st" = lineage ] && [ ! -e "$d/noboot" ] && echo 1; exit 0 ;;
	"getprop ro.lineage.version") echo 24.0-fake; exit 0 ;;
	"getprop ro.boot.slot_suffix") echo _a; exit 0 ;;
	for\ p\ in*) [ -e "$d/noud" ] && exit 1; echo /dev/block/by-name/userdata; exit 0 ;;
	"ls -la /sys/fs/pstore"*) echo "fake pstore"; [ -e "$d/nopstore" ] || echo "[  142.017744] doha_return: wiped the first 64 MiB of /dev/block/by-name/userdata"; exit 0 ;;
	"ls -laR /metadata"*|"cat /tmp/recovery.log"*|"cat /etc/recovery.fstab"*) echo "fake ${args[*]:1:1}"; exit 0 ;;
	esac ;;
esac
exec "$(dirname "$0")/adb.base" "$@"
FAKE
	cat > "$t/bin/fastboot" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); st=$(cat "$d/state")
args=("$@"); [ "$1" = -s ] && args=("${@:3}")
echo "fastboot ${args[*]}" >> "$d/steps"
case ${args[0]} in
devices) [ "$st" = fastboot ] && printf '%s\tfastboot\n' "$(cat "$d/serial")"; exit 0 ;;
reboot) if [ "${args[1]:-}" = recovery ]; then [ -e "$d/norec" ] && exit 1; if [ -e "$d/recandroid" ]; then echo lineage > "$d/state"; else echo recovery > "$d/state"; fi; else echo lineage > "$d/state"; fi; exit 0 ;;
erase) echo "erased ${args[1]}" >> "$d/erased"; exit 0 ;;
esac
exit 1
FAKE
	chmod +x "$t/bin/adb" "$t/bin/fastboot"
	cat > "$t/bin/lsusb" <<'FAKE'
#!/bin/bash
echo "Bus 001 Device 004: ID 22b8:2e81 Motorola PCS"
FAKE
	chmod +x "$t/bin/lsusb"
	# scenario setup: sb=back|zero, mark=1|0, size
	mk() { # sb mark size
		rm -f "$t/steps" "$t/erased" "$t/nofb" "$t/noroot" "$t/rootslow" "$t/rootn" "$t/nodata" "$t/noboot" "$t/noud" "$t/nopstore" "$t/norec" "$t/recandroid" "$t/hang"; echo android > "$t/state"
		head -c "${3:-67108864}" /dev/zero > "$t/ud.bin"
		[ "$1" = back ] && { printf '\x10\x20\xf5\xf2' | dd of="$t/ud.bin" bs=1 seek=$((0x400)) conv=notrunc 2> /dev/null
			printf '\x10\x20\xf5\xf2' | dd of="$t/ud.bin" bs=1 seek=$((0x1400)) conv=notrunc 2> /dev/null; }
		head -c 4096 /dev/zero > "$t/marker.bin"
		[ "$2" = 1 ] && printf 'DOHA_RETURN_LATE_MARKER probe uptime 99\n' | dd of="$t/marker.bin" conv=notrunc 2> /dev/null
		rm -rf "$t/logs"
	}
	runp() { PATH=$t/bin:$PATH DOHA_LOGS=$t/logs PROBE_POLL=0.05 PROBE_FB_TIMEOUT=${FBT:-5} PROBE_REC_TIMEOUT=5 PROBE_BL_TIMEOUT=5 PROBE_BOOT_TIMEOUT=5 PROBE_ADB_TIMEOUT=5 bash "$0" run r1 2>&1; }
	local order
	mk back 1; o=$(runp); rc=$?
	doha_expect verdict_writer_after_us "$(grep -c 'VERDICT: writer after us' <<< "$o")" 1
	doha_expect run_ok_rc "$rc" 0
	order=$(grep -E '^(adb root|adb shell /vendor/bin/doha_return.sh probe-r1 -tobootloader|fastboot reboot recovery|adb reboot bootloader|fastboot erase userdata|fastboot reboot)$' "$t/steps" | tr '\n' ';')
	doha_expect step_order "$order" "adb root;adb shell /vendor/bin/doha_return.sh probe-r1 -tobootloader;fastboot reboot recovery;adb root;adb reboot bootloader;fastboot erase userdata;fastboot reboot;"
	doha_expect no_set_active "$(grep -c set_active "$t/steps")" 0
	doha_expect od_written "$([ -s "$t/logs/r1/recovery/userdata-64M.od" ] && echo y)" y
	doha_expect data_verdict_ran "$(grep -c '^PASS mobile data off' <<< "$o")" 1
	mk back 0; o=$(runp)
	doha_expect verdict_lost_writes "$(grep -c 'VERDICT: lost writes' <<< "$o")" 1
	mk zero 0; o=$(runp)
	doha_expect verdict_return_worked "$(grep -c 'VERDICT: return worked' <<< "$o")" 1
	doha_expect erased_after_verdict "$(cat "$t/erased" 2> /dev/null)" "erased userdata"
	mk zero 1; touch "$t/nofb"; o=$(FBT=1 runp); rc=$?
	doha_expect timeout_rc "$rc" 3
	doha_expect timeout_msg "$(grep -c 'stuck, owner needed' <<< "$o")" 1
	doha_expect timeout_lsusb "$(grep -q "ID 22b8" <<< "$o" && echo y)" y
	doha_expect timeout_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	mk zero 1 1000; o=$(runp); rc=$?
	doha_expect dump_empty_rc "$rc" 4
	doha_expect dump_empty_msg "$(grep -c 'REFUSING to erase' <<< "$o")" 1
	doha_expect dump_empty_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	mk zero 1 0; o=$(runp); rc=$?
	doha_expect dump_zero_len_rc "$rc" 4
	mk zero 1; touch "$t/noroot"; o=$(runp); rc=$?
	doha_expect noroot_rc "$rc" 4
	doha_expect noroot_no_fastboot "$(grep -c 'fastboot' "$t/steps")" 0
	o=$(PATH=$t/bin:$PATH bash "$0" dry 2>&1); doha_expect dry_prints "$(grep -c 'erase userdata' <<< "$o")" 1
	# (1) racing adb root: first is_root calls still see the old adbd
	mk zero 1; touch "$t/rootslow"; o=$(runp); rc=$?
	doha_expect rootrace_rc "$rc" 0
	doha_expect rootrace_waited "$(grep -c '^adb wait-for-device$' "$t/steps" | awk '$1 >= 1 { print "y" }')" y
	# (2) no doha_return line in pstore: refuse before any dump or erase
	mk zero 1; touch "$t/nopstore"; o=$(runp); rc=$?
	doha_expect nopstore_rc "$rc" 4
	doha_expect nopstore_msg "$(grep -c 'no .doha_return: wiped the first. line' <<< "$o")" 1
	doha_expect nopstore_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	# (3) mobile data off before boot_completed, SIM reported, also when boot never completes
	mk zero 1; o=$(runp)
	doha_expect data_early "$(awk '/settings put global device_provisioning_mobile_data/ && !d { d = NR } /getprop sys.boot_completed/ && !b { b = NR } END { print (d && b && d < b) ? "y" : "n" }' "$t/steps")" y
	doha_expect sim_reported "$(grep -c '^SIM: DataSIM' <<< "$o")" 1
	mk zero 1; touch "$t/noboot"; o=$(runp); rc=$?
	doha_expect noboot_rc "$rc" 3
	doha_expect noboot_data_off "$(grep -c 'settings put global device_provisioning_mobile_data 0' "$t/steps" | awk '$1 >= 1 { print "y" }')" y
	mk zero 1; touch "$t/nodata"; o=$(runp)
	doha_expect data_warn "$(grep -c 'WARN: could not turn mobile data off' <<< "$o")" 1
	# (6) reboot recovery fails / lands in Android
	mk zero 1; touch "$t/norec"; o=$(runp); rc=$?
	doha_expect norec_rc "$rc" 1
	doha_expect norec_msg "$(grep -c 'fastboot reboot recovery failed' <<< "$o")" 1
	doha_expect norec_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	mk zero 1; touch "$t/recandroid"; o=$(runp); rc=$?
	doha_expect recandroid_rc "$rc" 3
	doha_expect recandroid_msg "$(grep -c 'booted Android instead of recovery' <<< "$o")" 1
	doha_expect recandroid_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	# (7) no by-name userdata: refuse, no mmcblk guess
	mk zero 1; touch "$t/noud"; o=$(runp); rc=$?
	doha_expect noud_rc "$rc" 4
	doha_expect noud_msg "$(grep -c 'not found by name' <<< "$o")" 1
	doha_expect noud_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	doha_expect no_mmcblk_guess "$(grep -c 'mmcblk0p80' "$0" | awk '$1 <= 3 { print "y" }')" y
	# (4) a wedged adb call is cut by its timeout: fake adb that sleeps on exec-out
	mk zero 1; touch "$t/hang"
	mv "$t/bin/adb" "$t/bin/adb.nohang"
	printf '#!/bin/bash\n[ -e "$(dirname "$(dirname "$0")")/hang" ] && case "$*" in *exec-out*) sleep 30 ;; esac\nexec "$(dirname "$0")/adb.nohang" "$@"\n' > "$t/bin/adb"; chmod +x "$t/bin/adb"
	o=$(PROBE_CALL_TIMEOUT=1 PROBE_LONG_TIMEOUT=1 runp); rc=$?
	doha_expect call_timeout_rc "$rc" 4
	doha_expect call_timeout_no_erase "$([ -e "$t/erased" ] && echo y || echo n)" n
	mv "$t/bin/adb.nohang" "$t/bin/adb"
	# (5) INT/TERM/HUP while waiting for fastboot: state line, rc, nothing erased
	local sig pid
	for sig in INT TERM HUP; do
		mk zero 1; touch "$t/nofb"
		( PATH=$t/bin:$PATH DOHA_LOGS=$t/logs PROBE_POLL=0.05 PROBE_FB_TIMEOUT=60 PROBE_ADB_TIMEOUT=5 bash -c 'trap "" INT HUP; exec bash "$0" run "$1"' "$0" "sig$sig" > "$t/sig.out" 2>&1 ) &
		pid=$!; sleep 2; kill -$sig $pid 2> /dev/null; wait $pid; rc=$?
		doha_expect "sig_${sig}_rc" "$rc" "$(case $sig in INT) echo 130 ;; TERM) echo 143 ;; HUP) echo 129 ;; esac)"
		doha_expect "sig_${sig}_state" "$(grep -c 'Likely phone state' "$t/sig.out")" 1
		doha_expect "sig_${sig}_no_erase" "$([ -e "$t/erased" ] && echo y || echo n)" n
	done
	: > "$t/steps"; PATH=$t/bin:$PATH bash "$0" dry > /dev/null 2>&1; doha_expect dry_touches_nothing "$(wc -c < "$t/steps")" 0
	rm -rf "$t"
	doha_summary "return-probe.sh selftest"
}

case ${1:-} in
selftest) . "$A/lib/doha-test.sh"; doha_int_default "$@"; selftest_all; exit $? ;;
dry)
	cat <<'EOT'
return-probe.sh dry run: planned steps (nothing is run)
 1 adb root; wait for the new adbd, poll until uid 0 (else refuse)
 2 adb shell dmesg -w > <logs>/<run>/dmesg-return.txt; adb shell /vendor/bin/doha_return.sh probe-<run> -tobootloader
 3 wait for fastboot (<= 300 s, else lsusb 22b8 + "stuck, owner needed")
 4 fastboot reboot recovery; wait adb state recovery; adb root
 5 save /metadata listing, recovery.log, pstore (needs a doha_return line, else stop); userdata by name only; dump userdata 64 MiB (od) and block 16640 (marker)
 6 verdict (superblocks zero / writer after us / lost writes); refuse to go on if the dump is not 64 MiB
 7 adb reboot bootloader; fastboot erase userdata; fastboot reboot (no set_active); mobile data off as soon as adb answers (SIM reported); wait boot_completed; mobile-data steps
 every adb/fastboot call has a timeout; INT/TERM/HUP print the likely phone state and next step
EOT
	exit 0 ;;
run)
	[ $# -ge 2 ] || { echo "usage: $0 run <runname> | selftest | dry" >&2; exit 2; }
	src_tb; doha_int_default "$@"; guard; probe_run "$2" ;;
*) echo "usage: $0 run <runname> | selftest | dry" >&2; exit 2 ;;
esac
