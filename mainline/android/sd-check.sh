#!/bin/bash
# microSD check for the mainline Android image (doha_android#367, backlog
# 130; the manual steps are docs/mainline/SDCARD.md on the sd-367 branch,
# this automates steps 1, 3, 4 and 6). Written at the desk, NOT yet run on
# the phone. Drives only the test unit (doha_guard) and needs `adb root`.
#
# Usage: sd-check.sh run <runname> [--suspend] [--any-fs] [--scratch-write [--scratch-label NAME]]
#                                                (logs: ~/doha/mainline/logs/<runname>/)
#        sd-check.sh selftest                    (fake adb, no phone)
# Env: SD_SUSPEND_MIN (whole minutes for the --suspend cycle, default 10),
#      SLEEP_CHECK (path of sleep-check.sh, default the one next to this script),
#      SD_SLEEP_TIMEOUT (s, default SD_SUSPEND_MIN*60+600: sleep-check.sh is killed after that).
#
# Checks, each PASS / FAIL / SKIP:
#  1. controller: /sys/class/mmc_host/mmc1 exists (sdhc_2 at 4784000.mmc) and
#     dmesg has no -110 / "unsupportable voltage" for mmc1.
#  2. card present: an mmc1:* card node exists. The cd-gpio (tlmm 98) level
#     from debugfs is logged. NO CARD = everything below is SKIP, not FAIL.
#  3. speed: the "mmc1: new ... card" dmesg line (SDR104/DDR50/...) is logged;
#     PASS only if that line is newer than the start of this run (a card
#     enumerated before it, e.g. at boot, is SKIP: re-insert the card).
#  4. Android: `sm list-volumes` has a public volume that is mounted.
#  5. integrity: a 256 MB pattern is written to /mnt/media_rw/<uuid>/ with a
#     sha256 taken from the stream, caches dropped, file read back, hashes
#     compared; the file is deleted afterwards (also on mismatch). Refused
#     (SKIP) if free space is under 512 MB.
#  6. --suspend: sleep-check.sh <run>-sleep $SD_SUSPEND_MIN with the card in
#     (the card needs to be mounted first), then checks 4 and 5 again.
# A plain run (check 5) writes only to a vfat, exfat or ext4 volume; NTFS and
# unknown filesystems are SKIP with nothing written unless --any-fs is given.
# A read-only mount (NTFS cards mount read-only through ntfs-3g) makes check 5 SKIP; the hashes must also look like sha256 hex, else FAIL.
# --scratch-write (#367): replaces check 5
# by a 16 MB random-data write on a SCRATCH card only. Refused (FAIL, nothing
# written) unless the mounted volume's /proc/mounts fstype is vfat or exfat,
# it is mounted rw AND its label (blkid) is DOHASCRATCH, or the NAME of
# --scratch-label. Never NTFS/ext/fuseblk. The file is written with its
# sha256 taken from the stream, then read back twice (sync + drop_caches
# before each read), both hashes compared with the written one, then deleted.
# With --suspend the cycle runs between the write and the read-back. The
# cycle is sleep-check.sh (under `timeout`; PASS needs suspend_stats/success to
# rise during the cycle): it wakes the phone with a DeskClock alarm and never
# writes /sys/class/rtc/rtc0/wakealarm itself. On a bring-up-timer image
# (androidboot.doha.timeout) THIS script arms the wakealarm for the cycle to
# min(cycle end + 2 min, deadline - boottime - 60 s), refused under 30 s, and
# re-arms the timer's deadline afterwards and on EXIT/INT/TERM/HUP, like
# bt-s2idle-check.sh: one phone-side shell snippet writes 0 then +N (this RTC
# answers EBUSY on an overwrite), reads it back within +-3 s and retries. If
# the re-arm still fails the snippet holds a wake lock, retries more, then
# `setprop debug.doha.return 1` and the script ends FAIL with rc 4. After a
# failed cycle the re-arm first waits (bounded) for adb to come back. It
# refuses to cycle when the deadline is under cycle + 3 min away or when the
# timer cannot be read (adb failed, empty /proc/cmdline: only a successful
# read with no androidboot.doha.timeout means no timer). No timer: wakealarm
# is not touched.
# Prints "INFO fs=<type> rw|ro" for the mounted volume (log fs.txt).
# Never formats (no `sm partition`, mkfs), never touches any file but its own
# doha-sd-check-<run>-<pid>-<random>.bin in its own dir doha-sd-check/ on the card (removed by exact path, also on INT/TERM/HUP). No mobile data is touched.
# Linked from docs/mainline/SDCARD.md (Test section).
set -u
. "$(dirname "$0")/lib/doha-test.sh"
DOHA_SKIP=0
doha_skip() { DOHA_SKIP=$((DOHA_SKIP + 1)); echo "SKIP $*"; }
SIZE=268435456 MINFREE_KB=524288
SCRATCH_SIZE=16777216 SCRATCH_MINFREE_KB=65536

# sd_mounted: prints "<uuid>" of the first mounted public volume, else nothing.
sd_mounted() {
	doha_sh sm list-volumes | tr -d '\r' | awk '$1 ~ /^public:/ && $2 == "mounted" { print $3; exit }'
}
# sd_mountinfo uuid: "<fstype> <options>" of /mnt/media_rw/<uuid> from /proc/mounts.
sd_mountinfo() {
	doha_sh "grep ' /mnt/media_rw/$1 ' /proc/mounts" | tr -d '\r' | awk 'NR == 1 { print $3, $4 }'
}
# sd_label uuid: label of the volume's block device (blkid), empty if unreadable.
sd_label() {
	local id
	id=$(doha_sh sm list-volumes | tr -d '\r' | awk -v u="$1" '$1 ~ /^public:/ && $3 == u { print $1; exit }')
	case $id in ''|*[!A-Za-z0-9:,._-]*) return 0 ;; esac
	doha_sh "blkid /dev/block/vold/$id" | tr -d '\r' | sed -n 's/.*[ \t]LABEL="\([^"]*\)".*/\1/p' | head -1
}
# sd_cleanup: removes exactly the one test file (and its dir, only if we made
# it and it is empty: rmdir never removes a non-empty dir). Idempotent; runs
# on every exit path via the trap below.
SD_F='' SD_DIR='' SD_MADE=0
sd_cleanup() {
	local f=$SD_F d=$SD_DIR m=$SD_MADE
	SD_F='' SD_DIR='' SD_MADE=0
	# short timeout per call: with adb gone this must not stall the exit path
	# sd_final ignores TERM; an ignored signal is inherited, so timeout could not stop adb. Reset it in a subshell.
	[ -n "$f" ] && ( trap - TERM INT HUP; AT=${SD_CLEAN_AT:-5} doha_sh "rm -f $f" ) > /dev/null 2>&1
	[ "$m" = 1 ] && [ -n "$d" ] && ( trap - TERM INT HUP; AT=${SD_CLEAN_AT:-5} doha_sh "rmdir $d" ) > /dev/null 2>&1
	return 0
}
# Timer images (#367, backlog 740, 799a): a suspend there must never leave the
# RTC wakealarm at 0 and must never need the owner's power key. All RTC work is
# done by SD_PHONE, one shell snippet run on the phone (pattern of
# bt-s2idle-check.sh): wakealarm is written 0 then +N (EBUSY on a direct
# overwrite), read back within +-3 s of since_epoch + N, retried. N =
# min(W, timer deadline - boottime - MG), floored at MIN. FLOOR=1 (the final
# re-arm) raises a smaller N to MIN, else under MIN is refused. FALLBACK=1: when
# 3 tries fail, hold a wake lock, try 5 more times, then `setprop
# debug.doha.return 1`. Phone rc (host: SDRC line): 0 armed, 2 no usable
# deadline (nothing written), 3 write failed (no fallback), 4 gave up (wake lock
# held, phone told to return), 5 refused as under MIN (nothing written).
# SDHOOK (set only by the selftest's fake phone) lets it supply rtc_write.
SD_PHONE='
sdphone() {
rt=$R/sys/class/rtc/rtc0
if [ -z "$SDHOOK" ]; then rtc_write() { echo "$1" > $rt/wakealarm; }; fi
calc() {
	tmo=$(tr " " "\n" < $R/proc/cmdline | sed -n "s/^androidboot.doha.timeout=//p" | head -1)
	read up _ < $R/proc/uptime; up=${up%%.*}
	case $tmo in ""|*[!0-9]*) return 2 ;; esac
	# the init rule (#256: mksh arithmetic is 32 bit, so 10+ digits wrap, and a leading
	# zero is octal): 60..99999999, no leading zero, else init falls back to 1800 s
	case $tmo in 0*|?????????*) tmo=1800 ;; esac
	[ "$tmo" -ge 60 ] || tmo=1800
	case $up in ""|*[!0-9]*|?????????*) return 2 ;; esac
	v=$((tmo - up - MG))
	if [ "$W" -gt 0 ] && [ "$W" -lt "$v" ]; then v=$W; fi
	if [ "$v" -lt "$MIN" ]; then
		if [ "$FLOOR" = 1 ]; then v=$MIN; else return 5; fi
	fi
	return 0
}
held() {
	n=$(cat $rt/since_epoch); a=$(cat $rt/wakealarm)
	case "$n$a" in ""|*[!0-9]*) return 1 ;; esac
	[ "$a" -ge $((n + v - 3)) ] && [ "$a" -le $((n + v + 3)) ]
}
put() { calc || return $?; rtc_write 0 2>/dev/null; rtc_write +$v 2>/dev/null; held; }
i=0
while [ $i -lt 3 ]; do
	put; r=$?
	if [ $r = 0 ]; then echo "SDARM +$v"; return 0; fi
	if [ $FALLBACK != 1 ] && { [ $r = 2 ] || [ $r = 5 ]; }; then return $r; fi
	i=$((i + 1)); sleep 1
done
if [ $FALLBACK != 1 ]; then return 3; fi
echo "SDARM first tries failed, holding a wake lock"
echo sd-check > $R/sys/power/wake_lock
i=0
while [ $i -lt 5 ]; do
	sleep 2; i=$((i + 1)); put; r=$?
	if [ $r = 0 ]; then echo "SDARM +$v on fallback try $i"; echo sd-check > $R/sys/power/wake_unlock; return 0; fi
done
echo "SDARM FAILED for good: wake lock held, setprop debug.doha.return 1"
setprop debug.doha.return 1
return 4
}
'
# sd_phone_rtc W MG MIN FLOOR FALLBACK: runs SD_PHONE. rc 1 = adb failed or no
# SDRC line (the phone did nothing we know of), else the phone's rc (above).
sd_phone_rtc() {
	local o r
	o=$(AT=${SD_RTC_AT:-60} doha_sh_out "SDPH=1; W=$1; MG=$2; MIN=$3; FLOOR=$4; FALLBACK=$5; $SD_PHONE
sdphone; echo SDRC \$?") || return 1
	printf '%s\n' "$o" | grep -v '^SDRC ' | sed 's/^/sd-check: phone: /'
	r=$(printf '%s\n' "$o" | sed -n 's/^SDRC \([0-9][0-9]*\)$/\1/p' | tail -1)
	[ -n "$r" ] || return 1
	return "$r"
}
SD_ARMED=0 SD_RF=0 SD_CHILD='' ANYFS=0
# sd_uptime: whole seconds of /proc/uptime (boottime); rc 1 when unreadable.
sd_uptime() {
	local o
	o=$(doha_sh_out 'read up _ < /proc/uptime; echo ${up%.*}') || return 1
	case $o in ''|*[!0-9]*) return 1 ;; esac
	echo "$o"
}
# sd_deadline: prints the seconds left to the timer deadline minus 5 (at least 5; a
# cycle is only started with >= cycle + 180 s left, see sd_run). Return 1: the
# timer could not be read (adb failed or timed out, empty /proc/cmdline, bad
# number): refuse, never "no timer". Return 2: a successful read of a non-empty
# cmdline without androidboot.doha.timeout: no timer at all.
sd_deadline() {
	local cl tmo up left
	cl=$(doha_sh_out 'cat /proc/cmdline') || return 1
	[ -n "$cl" ] || return 1
	tmo=$(printf '%s\n' "$cl" | tr ' ' '\n' | sed -n 's/^androidboot\.doha\.timeout=//p' | head -1)
	[ -n "$tmo" ] || return 2
	case $tmo in *[!0-9]*) return 1 ;; esac
	up=$(sd_uptime) || return 1
	left=$(( tmo - up - 5 )); [ "$left" -lt 5 ] && left=5
	echo "$left"
}
# sd_rearm: puts the timer's deadline back (floor 5 s, margin 5 s). Waits
# (bounded by SD_REARM_WAIT, default 180 s) for adb first: after a failed
# sleep-check the phone may still be suspended with adb offline. Runs in a
# subshell with INT/TERM/HUP at their defaults (sd_final ignores them, and an
# ignored signal would be inherited by the adb calls, so `timeout` could not
# stop them). On failure FAILs and sets SD_RF (rc 4 at the end).
sd_rearm() {
	local rc=1 try=0
	[ "$SD_ARMED" = 1 ] || return 0
	SD_ARMED=0
	( trap - TERM INT HUP; doha_wait_adb "${SD_REARM_WAIT:-180}" ) || {
		doha_fail "re-arm: adb did not come back within ${SD_REARM_WAIT:-180} s, wakealarm not restored (the cycle alarm or the timer should still bring the phone back; else hold power 15 s)"
		SD_RF=1; return 1; }
	while [ "$try" -lt 3 ]; do
		try=$((try + 1))
		# adbd may have come back non-root (restart or reboot): the RTC writes need root
		( trap - TERM INT HUP; doha_root ) || true
		( trap - TERM INT HUP; sd_phone_rtc 0 5 5 1 1 ); rc=$?
		[ "$rc" = 0 ] && { echo "sd-check: cleanup: timer deadline re-armed (read back)"; return 0; }
		[ "$rc" = 4 ] && break
		( trap - TERM INT HUP; doha_wait_adb 30 )
	done
	if [ "$rc" = 4 ]; then doha_fail "re-arm: wakealarm would not read back; the phone holds a wake lock and was told to return (debug.doha.return 1)"
	else doha_fail "re-arm: failed after $try tries (rc $rc); if the phone does not return to LineageOS by the timer, hold power 15 s"; fi
	SD_RF=1; return 1
}
# re-arm first: it is what keeps the phone from needing the power key; cleanup (adb calls, each time-limited) comes after.
sd_final() {
	trap - EXIT; trap '' INT TERM HUP
	# wait for sleep-check to exit, so it can't touch the alarm after the re-arm
	[ -n "$SD_CHILD" ] && { kill "$SD_CHILD" 2> /dev/null; wait "$SD_CHILD" 2> /dev/null; }
	sd_rearm; sd_cleanup
	[ "$SD_RF" = 0 ] || return 4
	return 0
}
sd_sig() { local r; sd_final; r=$?; [ "$r" = 0 ] && r=$1; exit "$r"; }
sd_exit() { sd_final || exit 4; }
trap sd_exit EXIT
trap 'sd_sig 130' INT
trap 'sd_sig 143' TERM
trap 'sd_sig 129' HUP
# sd_dirflag dir: sets SD_DIR, and SD_MADE=1 when the dir does not exist yet (so
# only a dir we made is rmdir'd). 1 when adb failed: then nothing is written.
sd_dirflag() {
	local e
	e=$(doha_sh_out "[ -d $1 ] && echo yes") || return 1
	SD_DIR=$1; [ "$e" = yes ] || SD_MADE=1
	return 0
}
# sd_suspends: suspend_stats/success on the phone (a number), rc 1 when unreadable.
sd_suspends() {
	local o
	o=$(doha_sh_out 'cat /sys/power/suspend_stats/success') || return 1
	case $o in ''|*[!0-9]*) return 1 ;; esac
	echo "$o"
}
# sd_integrity label uuid: check 5 on /mnt/media_rw/<uuid>.
sd_integrity() {
	local lb=$1 u=$2 dir f free w r name mo mi fst
	# the run name goes into a device shell command and a file name: keep it plain
	name=$(printf %s "${SD_RUN:-run}" | tr -c 'A-Za-z0-9._-' _)
	dir=/mnt/media_rw/$u/doha-sd-check; f=$dir/doha-sd-check-$name-$$-$RANDOM.bin
	free=$(doha_sh df -k "/mnt/media_rw/$u" | awk 'END { print $4 }')
	case $free in ''|*[!0-9]*) doha_fail "$lb: can't read free space of /mnt/media_rw/$u"; return ;; esac
	if [ "$free" -lt "$MINFREE_KB" ]; then
		doha_skip "$lb: only $((free / 1024)) MB free on /mnt/media_rw/$u, refusing to write 256 MB (need 512 MB)"; return
	fi
	# a read-only mount (e.g. an NTFS card that vold mounts through ntfs-3g)
	# can't be written: SKIP, don't compare the shell's error words as hashes
	mi=$(sd_mountinfo "$u"); fst=${mi%% *}; mo=${mi#* }
	case ,$mo, in
	*,ro,*) doha_skip "$lb: /mnt/media_rw/$u is mounted read-only ($mo), not writing; write integrity needs a writable (FAT/exFAT) card"; return ;;
	esac
	# a plain run writes only filesystems it knows
	case $fst in
	vfat|exfat|ext4) ;;
	*) [ "$ANYFS" = 1 ] || { doha_skip "$lb: /mnt/media_rw/$u is '${fst:-unknown}', a plain run writes only vfat, exfat or ext4 (--any-fs overrides), nothing written"; return; } ;;
	esac
	if doha_sh "[ -e $f ]"; then doha_fail "$lb: $f already exists, not touching it"; return; fi
	sd_dirflag "$dir" || { doha_fail "$lb: can't tell whether $dir exists (adb failed), not writing"; return; }
	SD_F=$f   # set before the first write, so the trap removes it from here on
	doha_sh "mkdir -p $dir" > /dev/null
	w=$(AT=300 doha_sh "yes DOHA-SD-CHECK | head -c $SIZE | tee $f | sha256sum; sync" | awk 'NF { print $1; exit }')
	r=$(AT=300 doha_sh "echo 3 > /proc/sys/vm/drop_caches; sha256sum $f" | awk 'NF { print $1; exit }')
	sd_cleanup
	if ! [[ $w =~ ^[0-9a-f]{64}$ ]] || ! [[ $r =~ ^[0-9a-f]{64}$ ]]; then
		doha_fail "$lb: write or read did not produce sha256 hashes (got '${w:0:20}' and '${r:0:20}'), the card may not be writable"
	elif [ "$w" = "$r" ]; then doha_pass "$lb: 256 MB written and read back, sha256 ${w:0:12}"
	else doha_fail "$lb: read-back mismatch (wrote '${w:0:12}', read '${r:0:12}')"; fi
	doha_sh "[ -e $f ]" && doha_fail "$lb: test file still on the card, remove $f by hand"
}

# sd_scratch_write label uuid wantlabel: the guarded 16 MB write. Returns 0 and
# sets SC_HASH when the file is written (it stays on the card, SD_F set so the
# trap removes it); returns 1 after a FAIL (refusal or write error), writing
# nothing in the refusal cases.
SC_HASH=''
sd_scratch_write() {
	local lb=$1 u=$2 want=$3 dir f free name mi fst opts lab w
	SC_HASH=''
	mi=$(sd_mountinfo "$u"); fst=${mi%% *}; opts=${mi#* }
	case $fst in
	vfat|exfat) ;;
	*) doha_fail "$lb: scratch-write refused: /mnt/media_rw/$u is '${fst:-unknown}', only vfat or exfat scratch cards are written, nothing written"; return 1 ;;
	esac
	case ,$opts, in
	*,rw,*) ;;
	*) doha_fail "$lb: scratch-write refused: /mnt/media_rw/$u is not mounted rw ($opts), nothing written"; return 1 ;;
	esac
	lab=$(sd_label "$u")
	if [ "$lab" != "$want" ]; then
		doha_fail "$lb: scratch-write refused: volume label is '${lab:-unreadable}', need '$want' (name the scratch card with that label), nothing written"; return 1
	fi
	name=$(printf %s "${SD_RUN:-run}" | tr -c 'A-Za-z0-9._-' _)
	dir=/mnt/media_rw/$u/doha-sd-check; f=$dir/doha-sd-check-$name-$$-$RANDOM.bin
	free=$(doha_sh df -k "/mnt/media_rw/$u" | awk 'END { print $4 }')
	case $free in ''|*[!0-9]*) doha_fail "$lb: can't read free space of /mnt/media_rw/$u"; return 1 ;; esac
	if [ "$free" -lt "$SCRATCH_MINFREE_KB" ]; then
		doha_fail "$lb: only $((free / 1024)) MB free on the scratch card, need 64 MB, nothing written"; return 1
	fi
	if doha_sh "[ -e $f ]"; then doha_fail "$lb: $f already exists, not touching it"; return 1; fi
	sd_dirflag "$dir" || { doha_fail "$lb: can't tell whether $dir exists (adb failed), not writing"; return 1; }
	SD_F=$f
	doha_sh "mkdir -p $dir" > /dev/null
	w=$(AT=120 doha_sh "head -c $SCRATCH_SIZE /dev/urandom | tee $f | sha256sum; sync" | awk 'NF { print $1; exit }')
	if ! [[ $w =~ ^[0-9a-f]{64}$ ]]; then
		sd_cleanup; doha_fail "$lb: scratch write did not produce a sha256 (got '${w:0:20}')"; return 1
	fi
	SC_HASH=$w; return 0
}
# sd_scratch_verify label uuid: reads the file back twice (sync + drop_caches
# before each), compares both with SC_HASH, then deletes it.
sd_scratch_verify() {
	local lb=$1 u=$2 r1 r2
	case $SD_F in /mnt/media_rw/"$u"/doha-sd-check/*) ;;
	*) sd_cleanup; doha_fail "$lb: volume is now '$u', not the one the file was written to"; return 1 ;; esac
	r1=$(AT=120 doha_sh "sync; echo 3 > /proc/sys/vm/drop_caches; sha256sum $SD_F" | awk 'NF { print $1; exit }')
	r2=$(AT=120 doha_sh "sync; echo 3 > /proc/sys/vm/drop_caches; sha256sum $SD_F" | awk 'NF { print $1; exit }')
	sd_cleanup
	if ! [[ $r1 =~ ^[0-9a-f]{64}$ ]] || ! [[ $r2 =~ ^[0-9a-f]{64}$ ]]; then
		doha_fail "$lb: read-back gave no sha256 hashes ('${r1:0:20}', '${r2:0:20}')"
	elif [ "$r1" = "$SC_HASH" ] && [ "$r2" = "$SC_HASH" ]; then
		doha_pass "$lb: scratch 16 MB written and read back twice, sha256 ${SC_HASH:0:12}"
	else doha_fail "$lb: scratch read-back mismatch (wrote '${SC_HASH:0:12}', read '${r1:0:12}' and '${r2:0:12}')"; fi
}

sd_run() {
	local rc run=$1 susp=${2:-0} scr=${3:-0} want=${4:-DOHASCRATCH} L u lines speed gpio sc=0 mi fso left wake smin t0 sts ss0 ss1 sct scrc
	SD_RUN=$run; ANYFS=${5:-0}
	smin=${SD_SUSPEND_MIN:-10}
	case $smin in ''|*[!0-9]*|0*) echo "FAIL: SD_SUSPEND_MIN must be a whole number of minutes (1-9999), got '$smin'" >&2; return 2 ;; esac
	[ "${#smin}" -le 4 ] || { echo "FAIL: SD_SUSPEND_MIN too large: '$smin'" >&2; return 2; }
	doha_guard || return 2
	L=$(doha_logdir "$run") || return 2
	doha_root || { echo "FAIL: no adb root on the test build" >&2; return 2; }
	doha_sh 'mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null; true' > /dev/null
	t0=$(sd_uptime) || t0=''   # start of this run on the phone's clock: card events must be newer
	# 1. controller
	doha_sh dmesg | grep -iE 'mmc1|sdhci|4784000' | doha_redact > "$L/dmesg-mmc.txt"
	if doha_sh ls /sys/class/mmc_host/mmc1 > /dev/null; then
		if grep -qE 'mmc1:.*(-110|unsupportable voltage)|unsupportable voltage' "$L/dmesg-mmc.txt"; then
			doha_fail "controller: mmc1 present but dmesg shows -110 timeouts or unsupportable voltage"
		else doha_pass "controller: sdhc_2 (mmc1) present, no -110 / voltage errors in dmesg"; fi
	else doha_fail "controller: /sys/class/mmc_host/mmc1 missing (sdhc_2 did not probe)"; fi
	# 2. card
	gpio=$(doha_sh 'grep -E "gpio-98 " /sys/kernel/debug/gpio' | head -1)
	echo "cd-gpio: ${gpio:-unreadable}" | tee "$L/cd-gpio.txt"
	if ! doha_sh 'ls -d /sys/class/mmc_host/mmc1/mmc1:*' > /dev/null 2>&1; then
		doha_skip "card: none inserted (no mmc1:* node), the card checks need one"
		doha_skip "speed/volume/integrity: no card"
		sd_end "$L"; return $?
	fi
	doha_pass "card: present (mmc1:* node)"
	# 3. speed
	speed=$(grep -E 'mmc1: new .*card' "$L/dmesg-mmc.txt" | tail -1)
	sts=$(printf '%s\n' "$speed" | sed -n 's/^\[ *\([0-9][0-9]*\)\..*/\1/p')
	if [ -z "$speed" ]; then doha_fail "speed: no 'mmc1: new ... card' line in dmesg"
	elif [ -z "$t0" ] || [ -z "$sts" ]; then doha_fail "speed: can't tell whether '${speed#*mmc1: }' is from this run (uptime or dmesg timestamp unreadable)"
	elif [ "$sts" -ge "$t0" ]; then doha_pass "speed: ${speed#*mmc1: }"
	else doha_skip "speed: the card was enumerated at [$sts] before this run started ([$t0]); not a fresh event, re-insert the card to test it (${speed#*mmc1: })"; fi
	# 4. + 5.
	u=$(sd_mounted)
	if [ -n "$u" ]; then
		doha_pass "volume: public volume $u mounted"
		mi=$(sd_mountinfo "$u"); fso=${mi#* }
		case ,$fso, in *,rw,*) fso=rw ;; *,ro,*) fso=ro ;; *) fso='?' ;; esac
		echo "INFO fs=${mi%% *} $fso" | tee "$L/fs.txt"
		if [ "$scr" = 1 ]; then
			if sd_scratch_write scratch "$u" "$want"; then
				sc=1; [ "$susp" = 1 ] || sd_scratch_verify scratch "$u"
			fi
		else sd_integrity integrity "$u"; fi
	else doha_fail "volume: no mounted public volume in sm list-volumes"; doha_skip "integrity: no mounted volume"; fi
	doha_sh sm list-volumes > "$L/volumes.txt"
	# 6. suspend
	if [ "$susp" = 1 ]; then
		if [ -z "$u" ]; then doha_skip "suspend: card not mounted before, not cycling"
		elif [ "$scr" = 1 ] && [ "$sc" = 0 ]; then doha_skip "suspend: scratch write refused or failed, no file to check, not cycling"
		else
			wake=$(( smin * 60 + 120 ))
			left=$(sd_deadline); rc=$?
			if [ "$rc" = 1 ]; then doha_fail "suspend: can't read the bring-up timer (adb failed or timed out, empty /proc/cmdline or bad androidboot.doha.timeout), refusing to cycle"; sd_cleanup; sd_end "$L"; return $?; fi
			ss0=$(sd_suspends) || { doha_fail "suspend: can't read /sys/power/suspend_stats/success, not cycling (a pass needs a success delta)"; sd_cleanup; sd_end "$L"; return $?; }
			if [ "$rc" = 0 ]; then
				if [ "$left" -lt $(( wake + 180 )) ]; then
					doha_skip "suspend: bring-up timer deadline only $left s away, the cycle needs $(( wake + 180 )) s, not cycling"; sd_cleanup; sd_end "$L"; return $?
				fi
				SD_ARMED=1   # before the write: a failed write may leave the alarm at 0
				sd_phone_rtc "$wake" 60 30 0 0; rc=$?
				if [ "$rc" = 0 ]; then echo "suspend: wakealarm armed (read back), re-armed to the timer deadline afterwards"
				else doha_fail "suspend: wakealarm not armed (phone rc $rc: 1 adb failed, 2 no deadline, 3 no read-back, 5 under 30 s), not cycling"; sd_rearm; sd_cleanup; sd_end "$L"; return $?; fi
			fi
			echo "sleep-check $smin min with the card in (log $L/sleep-check.txt)"
			# in the background + wait: a TERM during the cycle runs the trap at once (a foreground child would defer it)
			sct=${SD_SLEEP_TIMEOUT:-$(( smin * 60 + 600 ))}
			timeout -k 15 "$sct" "${SLEEP_CHECK:-$(dirname "$0")/sleep-check.sh}" "$run-sleep" "$smin" > "$L/sleep-check.txt" 2>&1 &
			SD_CHILD=$!; wait "$SD_CHILD"; scrc=$?; SD_CHILD=''
			if [ "$scrc" = 0 ]; then
				doha_wait_adb 120 && doha_root || true
				ss1=$(sd_suspends) || ss1=''
				if [ -z "$ss1" ]; then doha_fail "suspend: sleep-check finished but suspend_stats/success is unreadable afterwards, no proof the phone suspended"; sd_cleanup
				elif [ "$ss1" -le "$ss0" ]; then doha_fail "suspend: sleep-check finished but suspend_stats/success did not rise ($ss0 -> $ss1): no suspend happened"; sd_cleanup
				else
					doha_pass "suspend: sleep-check cycle finished, suspend_stats/success $ss0 -> $ss1"
					u=$(sd_mounted)
					if [ -n "$u" ]; then doha_pass "suspend: volume $u still mounted after wake"
						if [ "$sc" = 1 ]; then sd_scratch_verify "scratch after wake" "$u"; else sd_integrity "integrity after wake" "$u"; fi
					else doha_fail "suspend: volume not mounted after wake"; sd_cleanup; fi
				fi
			elif [ "$scrc" = 124 ] || [ "$scrc" = 137 ]; then doha_fail "suspend: sleep-check.sh timed out after $sct s and was killed (tail of $L/sleep-check.txt)"; sd_cleanup
			else doha_fail "suspend: sleep-check.sh failed, rc $scrc (tail of $L/sleep-check.txt)"; sd_cleanup; fi
			sd_rearm
		fi
	fi
	sd_end "$L"
}
sd_end() {
	echo "sd-check: $DOHA_PASS passed, $DOHA_FAIL failed, $DOHA_SKIP skipped" | tee "$1/summary.txt"
	[ "$SD_RF" = 0 ] || return 4   # the wakealarm could not be re-armed: distinct rc
	[ "$DOHA_FAIL" = 0 ]
}

# ---- selftest ---------------------------------------------------------------
sd_fake() { # dir: fake adb with an SD card; state files in dir: nocard nohost mismatch free(kb) other
	local d=$1 ph; ph=$d/ph; mkdir -p "$d/bin" "$ph/sys/class/rtc/rtc0" "$ph/sys/power/suspend_stats" "$ph/proc"
	echo TESTUNIT01 > "$d/serial"; echo 3000000 > "$d/free"
	echo 1000000 > "$ph/sys/class/rtc/rtc0/since_epoch"; echo 0 > "$ph/sys/class/rtc/rtc0/wakealarm"
	echo 5 > "$ph/sys/power/suspend_stats/success"; echo '100.50 300.00' > "$ph/proc/uptime"; echo 'console=ttyMSM0 root=/dev/dm-0' > "$ph/proc/cmdline"
	# the phone-side RTC: a fake rtc_write (+N sets since_epoch + N, like sysfs), $d/rtcrefuse = refuse until
	# that many sleeps have run (the phone snippet sleeps between tries); setprop and the wake lock are recorded
	cat > "$d/hook.sh" <<'HOOK'
A=$R/sys/class/rtc/rtc0/wakealarm
rtc_write() {
	[ -e "$FD/rtcrefuse" ] && return 1
	echo "$1" >> "$FD/walog"
	case $1 in 0) echo 0 > $A ;; +*) echo $(( $(cat $R/sys/class/rtc/rtc0/since_epoch) + ${1#+} )) > $A ;; esac
}
sleep() { local c; c=$(cat "$FD/slc" 2>/dev/null || echo 0); c=$((c + 1)); echo $c > "$FD/slc"; [ -e "$FD/rtcrefuse" ] && [ "$c" -ge "$(cat "$FD/rtcrefuse")" ] && rm -f "$FD/rtcrefuse"; return 0; }
setprop() { echo "setprop $*" >> "$FD/setprop"; }
HOOK
	cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; root|wait-for-device) exit 0 ;; shell) shift ;; *) exit 0 ;; esac
# adb offline: the next $d/offcalls shell calls fail at once (a suspended phone)
if [ -s "$d/offcalls" ] && [ "$(cat "$d/offcalls")" -gt 0 ]; then echo $(( $(cat "$d/offcalls") - 1 )) > "$d/offcalls"; echo "OFFLINE $*" >> "$d/log"; exit 1; fi
case "$*" in
*"; echo DOHA_EOT") i=${*%; echo DOHA_EOT}; if [ -s "$d/adbfail" ]; then case "$i" in *"$(cat "$d/adbfail")"*) exit 1 ;; esac; fi; "$0" shell "$i" 2> /dev/null; echo DOHA_EOT; exit 0 ;;
*SDPH=1*) FD=$d R=$d/ph SDHOOK=1 sh -c "$(cat "$d/hook.sh")
$*" ;;
"cat /proc/cmdline") [ -e "$d/cmdempty" ] && exit 0; cat "$d/ph/proc/cmdline" ;;
*suspend_stats/success*) cat "$d/ph/sys/power/suspend_stats/success" ;;
true|"id -u"*) [ "$*" = "id -u" ] && echo 0 ;;
dmesg*) ts=150.000000; [ -e "$d/stale" ] && ts=1.000000; echo "[   $ts] mmc1: new ultra high speed SDR104 SDXC card at address 0001"; echo '[1.1] mmcblk1: mmc1:0001 SD64G p1'
	[ -e "$d/tmo" ] && echo '[1.2] mmc1: error -110 whilst initialising SD card' ;;
"ls /sys/class/mmc_host/mmc1") [ -e "$d/nohost" ] && exit 1 ;;
"ls -d /sys/class/mmc_host/mmc1/mmc1:*") [ -e "$d/nocard" ] && exit 1; echo /sys/class/mmc_host/mmc1/mmc1:0001 ;;
*gpio-98*) [ -e "$d/nocard" ] && echo ' gpio-98  (cd) in  lo IRQ' || echo ' gpio-98  (cd) in  hi IRQ' ;;
*/proc/uptime*) cut -d. -f1 "$d/ph/proc/uptime" ;;
"sm list-volumes") echo 'emulated;0 mounted null'; [ -e "$d/nocard" ] || { [ -e "$d/unmounted" ] && echo 'public:179,65 unmounted 6B3C-1A2B' || echo 'public:179,65 mounted 6B3C-1A2B'; } ;;
"df -k "*) printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\n/dev/fuse 60000000 100 %s 1%% /mnt/media_rw/x\n' "$(cat "$d/free")" ;;
grep*/proc/mounts*) fs=vfat; [ -e "$d/fstype" ] && fs=$(cat "$d/fstype"); m=rw; [ -e "$d/ro" ] && m=ro; echo "/dev/fuse /mnt/media_rw/6B3C-1A2B $fs $m,nosuid,nodev,noexec 0 0" ;;
blkid*) [ -e "$d/label" ] && echo "/dev/block/vold/public:179,65: LABEL=\"$(cat "$d/label")\" UUID=\"6B3C-1A2B\" TYPE=\"vfat\"" || echo '/dev/block/vold/public:179,65: UUID="6B3C-1A2B" TYPE="vfat"' ;;
"[ -e "*) [ -e "$d/leftover" ] && exit 0; [ -e "$d/wrote" ] && [ ! -e "$d/rmed" ] && exit 0; exit 1 ;;
*head\ -c*) touch "$d/wrote"; rm -f "$d/rmed"; [ -e "$d/failwrite" ] && exit 1
	[ -e "$d/slow" ] && { touch "$d/writing"; sleep 3; }; echo "aaaa1111bbbb2222aaaa1111bbbb2222aaaa1111bbbb2222aaaa1111bbbb2222  -" ;;
*sha256sum*) [ -e "$d/mismatch" ] && echo "ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000  f" || echo "aaaa1111bbbb2222aaaa1111bbbb2222aaaa1111bbbb2222aaaa1111bbbb2222  f" ;;
"rm -f "*) [ -e "$d/hangrm" ] && exec sleep 30; touch "$d/rmed" ;;
esac
exit 0
FAKE
	chmod +x "$d/bin/adb"
}
sd_selftest() {
	local t r oldpath=$PATH out al ss; t=$(mktemp -d) || return 1
	al=$t/ph/sys/class/rtc/rtc0/wakealarm ss=$t/ph/sys/power/suspend_stats/success
	DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; sd_fake "$t"; PATH=$t/bin:$PATH
	export DOHA_ROOT_SLEEP=0 DOHA_POLL=0 DOHA_LOGS=$t/logs; unset SERIAL S DOHA_SERIAL ANDROID_SERIAL
	# mksc file body: a fake sleep-check.sh that bumps suspend_stats/success (unless $t/nosusp) and runs body
	mksc() { printf '#!/bin/bash\n[ -e %s/nosusp ] || echo $(( $(cat %s) + 1 )) > %s\n%s\n' "$t" "$ss" "$ss" "$2" > "$1"; chmod +x "$1"; }
	# tmo N|none: the fake phone's cmdline with or without the bring-up timer
	tmo() { if [ "$1" = none ]; then echo 'console=ttyMSM0 root=/dev/dm-0'; else echo "console=ttyMSM0 androidboot.doha.timeout=$1 root=/dev/dm-0"; fi > "$t/ph/proc/cmdline"; }
	go() { # name args: runs sd_run in a subshell, prints its output, sets rc and counts
		: > "$t/log"; rm -f "$t/wrote" "$t/rmed"
		out=$( DOHA_PASS=0 DOHA_FAIL=0 DOHA_SKIP=0; sd_run "$@"; echo "rc=$?" ); }
	rm -rf "$t/logs"; go good1
	echo "$out" | grep -q 'rc=0' && echo "$out" | grep -q '1[0-9]* *passed\|[0-9] passed, 0 failed, 0 skipped' && r=ok || r=bad; doha_expect good_card "$r" ok
	echo "$out" | grep -q 'PASS integrity: 256 MB' && r=ok || r=no; doha_expect good_integrity "$r" ok
	echo "$out" | grep -q 'PASS speed: new ultra high speed SDR104' && r=ok || r=no; doha_expect good_speed "$r" ok
	[ -e "$t/rmed" ] && r=ok || r=no; doha_expect good_file_deleted "$r" ok
	doha_expect good_logs "$([ -s "$t/logs/good1/summary.txt" ] && echo y)" y
	touch "$t/mismatch"; go bad1
	echo "$out" | grep -q 'FAIL integrity: read-back mismatch' && echo "$out" | grep -q 'rc=1' && r=ok || r=no; doha_expect mismatch_fails "$r" ok
	[ -e "$t/rmed" ] && r=ok || r=no; doha_expect mismatch_file_deleted "$r" ok
	rm "$t/mismatch"; touch "$t/nocard"; go none1
	echo "$out" | grep -q 'rc=0' && echo "$out" | grep -q 'SKIP card: none' && ! echo "$out" | grep -q '^FAIL' && r=ok || r=no; doha_expect nocard_skips "$r" ok
	grep -qE 'head -c|rm -f' "$t/log" && r=wrote || r=clean; doha_expect nocard_no_write "$r" clean
	rm "$t/nocard"; echo 100000 > "$t/free"; go low1
	echo "$out" | grep -q 'SKIP integrity: only 97 MB free' && r=ok || r=no; doha_expect lowfree_refused "$r" ok
	grep -q 'head -c' "$t/log" && r=wrote || r=clean; doha_expect lowfree_no_write "$r" clean
	echo 3000000 > "$t/free"; touch "$t/unmounted"; go unm1
	echo "$out" | grep -q 'FAIL volume: no mounted public volume' && r=ok || r=no; doha_expect unmounted_fails "$r" ok; rm "$t/unmounted"
	# read-only mount (NTFS via ntfs-3g): integrity SKIPs, nothing written, no failure
	touch "$t/ro"; go ro1
	echo "$out" | grep -q 'SKIP integrity: .*read-only' && echo "$out" | grep -q 'rc=0' && ! echo "$out" | grep -q '^FAIL' && r=ok || r=no; doha_expect readonly_skips "$r" ok
	grep -qE 'head -c|mkdir|rm -f' "$t/log" && r=wrote || r=clean; doha_expect readonly_no_write "$r" clean; rm "$t/ro"
	touch "$t/tmo"; go tmo1; echo "$out" | grep -q 'FAIL controller' && r=ok || r=no; doha_expect timeout_fails "$r" ok; rm "$t/tmo"
	mksc "$t/sc" "echo \"\$@\" > $t/sleepargs"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go sus1 1
	echo "$out" | grep -q 'PASS suspend: volume 6B3C-1A2B still mounted' && grep -qx 'sus1-sleep 7' "$t/sleepargs" && r=ok || r=no; doha_expect suspend_cycle "$r" ok
	# --scratch-write: refuses NTFS and unlabeled/mislabeled/ro cards, writes 16 MB on a labeled vfat/exfat one
	noscratchwrite() { grep -qE 'head -c|mkdir|rm -f|tee ' "$t/log" && echo wrote || echo clean; }
	echo DOHASCRATCH > "$t/label"; echo fuseblk > "$t/fstype"; go scr_ntfs 0 1   # fstype fuseblk, correct label
	echo "$out" | grep -q 'FAIL scratch: scratch-write refused.*fuseblk' && echo "$out" | grep -q 'rc=1' && r=ok || r=no; doha_expect scratch_ntfs_refused "$r" ok
	doha_expect scratch_ntfs_no_write "$(noscratchwrite)" clean
	echo vfat > "$t/fstype"; rm "$t/label"; go scr_nolabel 0 1
	echo "$out" | grep -q "FAIL scratch: scratch-write refused: volume label is 'unreadable'" && r=ok || r=no; doha_expect scratch_vfat_unlabeled_refused "$r" ok
	doha_expect scratch_unlabeled_no_write "$(noscratchwrite)" clean
	echo OTHER > "$t/label"; go scr_wrong 0 1
	echo "$out" | grep -q "refused: volume label is 'OTHER'" && r=ok || r=no; doha_expect scratch_wrong_label_refused "$r" ok
	doha_expect scratch_wrong_label_no_write "$(noscratchwrite)" clean
	echo DOHASCRATCH > "$t/label"; touch "$t/ro"; go scr_ro 0 1
	echo "$out" | grep -q 'refused: .*not mounted rw' && r=ok || r=no; doha_expect scratch_ro_refused "$r" ok
	doha_expect scratch_ro_no_write "$(noscratchwrite)" clean; rm "$t/ro"
	echo ext4 > "$t/fstype"; go scr_ext 0 1
	echo "$out" | grep -q "refused: .*'ext4'" && r=ok || r=no; doha_expect scratch_ext4_refused "$r" ok
	doha_expect scratch_ext4_no_write "$(noscratchwrite)" clean
	echo vfat > "$t/fstype"; go scr_ok 0 1
	echo "$out" | grep -q 'PASS scratch: scratch 16 MB written and read back twice' && echo "$out" | grep -q 'rc=0' && ! echo "$out" | grep -q '^FAIL' && r=ok || r=no; doha_expect scratch_vfat_labeled_passes "$r" ok
	grep -q 'head -c 16777216 /dev/urandom' "$t/log" && ! grep -q 'head -c 268435456' "$t/log" && ! grep -q 'yes DOHA' "$t/log" && r=ok || r=no; doha_expect scratch_writes_16mb_only "$r" ok
	[ "$(grep -c 'drop_caches' "$t/log")" = 2 ] && grep -q 'sync; echo 3 > /proc/sys/vm/drop_caches' "$t/log" && r=ok || r=no; doha_expect scratch_two_synced_reads "$r" ok
	[ -e "$t/rmed" ] && r=ok || r=no; doha_expect scratch_file_deleted "$r" ok
	echo exfat > "$t/fstype"; echo MYCARD > "$t/label"; go scr_exfat 0 1 MYCARD
	echo "$out" | grep -q 'PASS scratch: scratch 16 MB' && r=ok || r=no; doha_expect scratch_exfat_custom_label_passes "$r" ok
	go scr_exfat2 0 1 DOHASCRATCH; echo "$out" | grep -q 'FAIL scratch: scratch-write refused' && r=ok || r=no; doha_expect scratch_custom_label_must_match "$r" ok
	echo vfat > "$t/fstype"; echo DOHASCRATCH > "$t/label"; touch "$t/mismatch"; go scr_bad 0 1
	echo "$out" | grep -q 'FAIL scratch: scratch read-back mismatch' && echo "$out" | grep -q 'rc=1' && [ -e "$t/rmed" ] && r=ok || r=no; doha_expect scratch_hash_mismatch_fails "$r" ok; rm "$t/mismatch"
	# --suspend: write first, then the cycle (sleep-check = DeskClock alarm), then read back
	mksc "$t/sc" "echo \"\$@\" > $t/sleepargs; [ -e $t/wrote ] && [ ! -e $t/rmed ] && echo filepresent > $t/sleepfile; true"
	rm -f "$t/sleepargs" "$t/sleepfile"; SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=4 go scr_sus 1 1
	echo "$out" | grep -q 'PASS scratch after wake: scratch 16 MB' && echo "$out" | grep -q 'rc=0' && grep -qx 'scr_sus-sleep 4' "$t/sleepargs" && [ -e "$t/sleepfile" ] && r=ok || r=no; doha_expect scratch_suspend_cycle "$r" ok
	[ "$(grep -c 'drop_caches' "$t/log")" = 2 ] && [ -e "$t/rmed" ] && r=ok || r=no; doha_expect scratch_suspend_read_after_wake "$r" ok
	touch "$t/mismatch"; SLEEP_CHECK=$t/sc go scr_sus2 1 1
	echo "$out" | grep -q 'FAIL scratch after wake: scratch read-back mismatch' && r=ok || r=no; doha_expect scratch_suspend_mismatch_fails "$r" ok; rm "$t/mismatch"
	rm -f "$t/sleepargs"; echo fuseblk > "$t/fstype"; SLEEP_CHECK=$t/sc go scr_sus3 1 1
	echo "$out" | grep -q 'SKIP suspend: scratch write refused' && [ ! -e "$t/sleepargs" ] && r=ok || r=no; doha_expect scratch_suspend_refused_no_cycle "$r" ok
	# timer image: the cycle arms wakealarm to min(wake, deadline), re-arms the deadline after, never leaves 0
	tmo 4000; echo 100.50 > "$t/ph/proc/uptime"; echo 0 > "$al"; rm -f "$t/walog"
	mksc "$t/sc" "cat $al > $t/alarm_at_sleep"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go tsus 1
	echo "$out" | grep -q 'rc=0' && ! echo "$out" | grep -q '^FAIL' && r=ok || r=no; doha_expect timer_suspend_passes "$r" ok
	doha_expect timer_alarm_armed_for_cycle "$(cat "$t/alarm_at_sleep")" 1000540        # 7*60+120 s
	doha_expect timer_alarm_rearmed_to_deadline "$(cat "$al")" 1003895             # 4000-100-5 s
	doha_expect timer_alarm_writes_zero_then_value "$(head -2 "$t/walog" | tr '\n' ' ')" '0 +540 '
	tmo 600; echo 1000000 > "$al"; rm -f "$t/walog" "$t/alarm_at_sleep"; SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go tshort 1
	echo "$out" | grep -q 'SKIP suspend: bring-up timer deadline only 495 s' && [ ! -e "$t/alarm_at_sleep" ] && [ ! -e "$t/walog" ] && r=ok || r=no; doha_expect timer_short_deadline_no_cycle "$r" ok
	tmo 4000; printf '#!/bin/bash\nexit 1\n' > "$t/scf"; chmod +x "$t/scf"; echo 0 > "$al"
	SLEEP_CHECK=$t/scf SD_SUSPEND_MIN=7 go tfail 1
	echo "$out" | grep -q 'FAIL suspend: sleep-check.sh failed' && doha_expect timer_failed_cycle_rearms "$(cat "$al")" 1003895
	# signals while the cycle runs: the deadline is re-armed, alarm never 0
	printf '#!/bin/bash\ntouch %s/insleep\nsleep 2\n' "$t" > "$t/scs"; chmod +x "$t/scs"
	for sig in INT TERM HUP; do
		rm -f "$t/insleep"; echo 0 > "$al"; : > "$t/log"
		SLEEP_CHECK=$t/scs SD_SUSPEND_MIN=7 bash "$0" run "tsig$sig" --suspend > "$t/sigout" 2>&1 & sp=$!
		for _ in $(seq 100); do [ -e "$t/insleep" ] && break; sleep 0.1; done
		kill -$sig $sp; wait $sp
		doha_expect "timer_signal_${sig}_rearms" "$(cat "$al")" 1003895
	done
	# order and hang: re-arm comes before cleanup, and a hanging cleanup adb call can't delay it
	printf '#!/bin/bash\ntouch %s/insleep\nsleep 3\n' "$t" > "$t/scs"
	echo vfat > "$t/fstype"; echo DOHASCRATCH > "$t/label"; rm -f "$t/insleep" "$t/rmed" "$t/wrote" "$t/leftover"; echo 0 > "$al"; : > "$t/log"
	SLEEP_CHECK=$t/scs SD_SUSPEND_MIN=7 bash "$0" run tord --suspend --scratch-write --scratch-label DOHASCRATCH > "$t/sigout" 2>&1 & sp=$!
	for _ in $(seq 100); do [ -e "$t/insleep" ] && break; sleep 0.1; done
	kill -TERM $sp; wait $sp
	a=$(grep -n 'SDPH=1' "$t/log" | tail -1 | cut -d: -f1); b=$(grep -n '^shell rm -f\|rm -f ' "$t/log" | tail -1 | cut -d: -f1)
	[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && r=ok || r="no a=$a b=$b"; doha_expect rearm_before_cleanup "$r" ok
	touch "$t/hangrm"; echo vfat > "$t/fstype"; rm -f "$t/insleep" "$t/rmed" "$t/wrote"; echo 0 > "$al"; : > "$t/log"; st=$(date +%s)
	SD_CLEAN_AT=1 SLEEP_CHECK=$t/scs SD_SUSPEND_MIN=7 bash "$0" run thang --suspend --scratch-write --scratch-label DOHASCRATCH > "$t/sigout" 2>&1 & sp=$!
	for _ in $(seq 100); do [ -e "$t/insleep" ] && break; sleep 0.1; done
	kill -TERM $sp; wait $sp; rm -f "$t/hangrm"
	doha_expect hang_cleanup_rearmed "$(cat "$al")" 1003895
	el=$(( $(date +%s) - st )); [ "$el" -lt 15 ] && r=ok || r="slow $el"; doha_expect hang_cleanup_bounded "$r" ok
	# non-timer image: wakealarm untouched by the suspend cycle
	tmo none; rm -f "$t/walog"; echo 0 > "$al"; SLEEP_CHECK=$t/sc go notimer 1
	doha_expect notimer_wakealarm_untouched "$(cat "$al"):$([ -e "$t/walog" ] && echo written || echo none)" 0:none
	doha_expect notimer_no_wakealarm_in_log "$(grep -c 'wakealarm' "$t/log")" 0
	# INFO fs line
	echo vfat > "$t/fstype"; go fsinfo; echo "$out" | grep -q '^INFO fs=vfat rw$' && r=ok || r=no; doha_expect info_fs_vfat_rw "$r" ok
	touch "$t/ro"; go fsro; echo "$out" | grep -q '^INFO fs=vfat ro$' && r=ok || r=no; doha_expect info_fs_ro "$r" ok; rm "$t/ro"
	rm -f "$t/fstype" "$t/label"
	doha_expect never_writes_wakealarm "$(grep -c wakealarm "$t/log")" 0
	grep -qE 'sm partition|mkfs|format' "$t/log" && r=formatted || r=never; doha_expect never_formats "$r" never
	# rm / destructive commands: only the exact test file, in its own dir
	grep -E '(^| )(rm|rmdir|dd|mkfs[.a-z0-9]*|sm) ' "$t/log" | grep -vE "^(-s [A-Z0-9]+ )?shell (rm -f /mnt/media_rw/[0-9A-F-]+/doha-sd-check/doha-sd-check-[A-Za-z0-9._-]+-[0-9]+-[0-9]+\.bin|rmdir /mnt/media_rw/[0-9A-F-]+/doha-sd-check|sm list-volumes)$" > "$t/bad" || true
	doha_expect only_own_file_removed "$([ -s "$t/bad" ] && cat "$t/bad" || echo clean)" clean
	# free space gate: 600 MB runs, 300 MB refuses
	echo 614400 > "$t/free"; go f600; echo "$out" | grep -q 'PASS integrity: 256 MB' && r=ok || r=no; doha_expect free600_runs "$r" ok
	echo 307200 > "$t/free"; go f300; echo "$out" | grep -q 'SKIP integrity: only 300 MB free' && ! grep -q 'head -c' "$t/log" && r=ok || r=no; doha_expect free300_refuses "$r" ok
	echo 3000000 > "$t/free"
	# no card is SKIP in every mode, nothing written
	touch "$t/nocard"; SLEEP_CHECK=$t/sc go none2 1
	echo "$out" | grep -q 'rc=0' && echo "$out" | grep -q 'SKIP card: none' && ! echo "$out" | grep -q '^FAIL' && ! grep -qE 'head -c|rm -f' "$t/log" && [ ! -e "$t/sleepargs.none" ] && r=ok || r=no; doha_expect nocard_suspend_skips "$r" ok
	rm "$t/nocard"
	# mid-write failure: reported, file still removed
	touch "$t/failwrite"; go fw1
	echo "$out" | grep -q 'FAIL integrity' && [ -e "$t/rmed" ] && r=ok || r=no; doha_expect midwrite_fail_cleans "$r" ok; rm "$t/failwrite"
	# signals during the write: the file is removed anyway
	for sig in INT TERM HUP; do
		rm -f "$t/writing" "$t/rmed" "$t/wrote"; touch "$t/slow"; : > "$t/log"
		bash "$0" run "sig$sig" > "$t/sigout" 2>&1 & sp=$!
		for _ in $(seq 100); do [ -e "$t/writing" ] && break; sleep 0.1; done
		kill -$sig $sp; wait $sp; rm -f "$t/slow"
		[ -e "$t/rmed" ] && grep -q 'rm -f /mnt/media_rw/6B3C-1A2B/doha-sd-check/doha-sd-check-sig' "$t/log" && r=ok || r=no; doha_expect "signal_${sig}_cleans" "$r" ok
	done
	# ---- #367 backlog 799a: RTC handling like bt-s2idle-check.sh, timer read, proof of suspend, fs gate
	tmo 4000; echo 100.50 > "$t/ph/proc/uptime"; echo vfat > "$t/fstype"; rm -f "$t/walog" "$t/setprop" "$t/ph/sys/power/wake_lock" "$t/ph/sys/power/wake_unlock" "$t/sleepargs"
	mksc "$t/sc" "echo \"\$@\" > $t/sleepargs"
	# a fake RTC that refuses every write: no cycle, FAIL, wake lock held, setprop debug.doha.return 1, rc 4
	echo 999 > "$t/rtcrefuse"; echo 0 > "$al"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go rrefuse 1
	echo "$out" | grep -q 'FAIL suspend: wakealarm not armed' && echo "$out" | grep -q 'FAIL re-arm: wakealarm would not read back' && echo "$out" | grep -q 'rc=4$' && r=ok || r=no; doha_expect rtc_refuses_fail_rc4 "$r" ok
	[ ! -e "$t/sleepargs" ] && r=ok || r=cycled; doha_expect rtc_refuses_no_cycle "$r" ok
	doha_expect rtc_refuses_wakelock "$(cat "$t/ph/sys/power/wake_lock" 2>/dev/null)" sd-check
	doha_expect rtc_refuses_setprop "$(grep -c '^setprop debug.doha.return 1$' "$t/setprop" 2>/dev/null)" 1
	# ... the same on a plain exit and under a TERM during the cycle
	rm -f "$t/setprop" "$t/ph/sys/power/wake_lock"
	# the RTC refuses a few writes, then takes them: retried, armed, no wake lock
	echo 2 > "$t/rtcrefuse"; rm -f "$t/slc"; echo 0 > "$al"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go rretry 1
	echo "$out" | grep -q 'PASS suspend: sleep-check cycle finished' && echo "$out" | grep -q 'rc=0$' && [ ! -e "$t/ph/sys/power/wake_lock" ] && r=ok || r=no; doha_expect rtc_retry_arms "$r" ok
	doha_expect rtc_retry_final_alarm "$(cat "$al")" 1003895
	# refuses 8 sleeps: arm fails (3 tries), the re-arm's first 3 tries fail, the fallback (wake lock) gets it on try 2
	echo 8 > "$t/rtcrefuse"; rm -f "$t/slc" "$t/setprop" "$t/ph/sys/power/wake_lock"; echo 0 > "$al"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go rfall 1
	echo "$out" | grep -q 'FAIL suspend: wakealarm not armed' && echo "$out" | grep -q 'rc=1$' && [ -e "$t/ph/sys/power/wake_lock" ] && [ -e "$t/ph/sys/power/wake_unlock" ] && [ ! -e "$t/setprop" ] && r=ok || r=no; doha_expect rtc_fallback_recovers_releases_lock "$r" ok
	doha_expect rtc_fallback_final_alarm "$(cat "$al")" 1003895
	rm -f "$t/rtcrefuse" "$t/slc" "$t/ph/sys/power/wake_lock" "$t/ph/sys/power/wake_unlock"
	# the phone snippet itself: under 30 s is refused with nothing written; the final re-arm floors at 5 s
	tmo 140; echo 777 > "$al"; rm -f "$t/walog"
	out=$( doha_guard > /dev/null; sd_phone_rtc 420 60 30 0 0 > /dev/null; echo "rc=$?" )
	doha_expect arm_under_30_refused "$out:$(cat "$al"):$([ -e "$t/walog" ] && echo written || echo none)" "rc=5:777:none"
	tmo 102; out=$( doha_guard > /dev/null; sd_phone_rtc 0 5 5 1 1 > /dev/null; echo "rc=$?" )
	doha_expect rearm_floor_5s "$out:$(cat "$al")" "rc=0:1000005"
	# #256: the snippet judges the timer like the phone's init (60..99999999, no leading zero, else 1800 s)
	# and never trusts a 10-digit value (mksh wraps it); a 9+ digit uptime is no reading
	echo 100 > "$t/ph/proc/uptime"
	for c in 120:1000015 4000000000:1001695 0900:1001695 59:1001695 099999999:1001695 100000000:1001695; do
		tmo "${c%%:*}"; echo 777 > "$al"
		out=$( doha_guard > /dev/null; sd_phone_rtc 0 5 5 0 0 > /dev/null; echo "rc=$?" )
		doha_expect "phone_timer_${c%%:*}" "$out:$(cat "$al")" "rc=0:${c#*:}"
	done
	tmo ''; echo 777 > "$al"
	out=$( doha_guard > /dev/null; sd_phone_rtc 0 5 5 0 0 > /dev/null; echo "rc=$?" )
	doha_expect phone_timer_empty_refused "$out:$(cat "$al")" "rc=2:777"
	tmo 4000; echo 1234567890.5 > "$t/ph/proc/uptime"; echo 777 > "$al"
	out=$( doha_guard > /dev/null; sd_phone_rtc 0 5 5 0 0 > /dev/null; echo "rc=$?" )
	doha_expect phone_uptime_10_digits_refused "$out:$(cat "$al")" "rc=2:777"
	echo 100.50 > "$t/ph/proc/uptime"
	tmo 4000
	# the timer read: a failed or empty read refuses (fail closed); a read without the key is "no timer"
	echo 'cat /proc/cmdline' > "$t/adbfail"; rm -f "$t/walog" "$t/sleepargs"; echo 0 > "$al"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go cmdfail 1
	echo "$out" | grep -q "FAIL suspend: can't read the bring-up timer" && [ ! -e "$t/sleepargs" ] && [ ! -e "$t/walog" ] && r=ok || r=no; doha_expect timer_read_failed_refuses "$r" ok
	: > "$t/adbfail"; touch "$t/cmdempty"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go cmdempty 1
	echo "$out" | grep -q "FAIL suspend: can't read the bring-up timer" && [ ! -e "$t/sleepargs" ] && [ ! -e "$t/walog" ] && r=ok || r=no; doha_expect timer_read_empty_refuses "$r" ok
	rm -f "$t/cmdempty" "$t/adbfail"
	# a failed sleep-check: the re-arm waits for adb (4 failed calls here) before touching the RTC
	printf '#!/bin/bash\necho 4 > %s/offcalls\nexit 1\n' "$t" > "$t/scoff"; chmod +x "$t/scoff"; echo 0 > "$al"
	SLEEP_CHECK=$t/scoff SD_SUSPEND_MIN=7 go offl 1
	lo=$(grep -n '^OFFLINE' "$t/log" | tail -1 | cut -d: -f1); ls=$(grep -n 'SDPH=1' "$t/log" | tail -1 | cut -d: -f1)
	[ "$(grep -c '^OFFLINE' "$t/log")" = 4 ] && [ -n "$lo" ] && [ -n "$ls" ] && [ "$ls" -gt "$lo" ] && r=ok || r="no lo=$lo ls=$ls"; doha_expect rearm_waits_for_adb "$r" ok
	doha_expect rearm_after_wait_alarm "$(cat "$al")" 1003895
	echo "$out" | grep -q 'FAIL suspend: sleep-check.sh failed' && echo "$out" | grep -q 'rc=1$' && r=ok || r=no; doha_expect failed_sleepcheck_fails "$r" ok
	# adb never comes back: bounded wait, FAIL, rc 4
	printf '#!/bin/bash\necho 1000000 > %s/offcalls\nexit 1\n' "$t" > "$t/scoff"; st=$(date +%s); echo 0 > "$t/offcalls"
	SD_REARM_WAIT=2 SLEEP_CHECK=$t/scoff SD_SUSPEND_MIN=7 go offn 1; echo 0 > "$t/offcalls"
	echo "$out" | grep -q 'FAIL re-arm: adb did not come back within 2 s' && echo "$out" | grep -q 'rc=4$' && [ $(( $(date +%s) - st )) -lt 30 ] && r=ok || r=no; doha_expect rearm_wait_bounded_rc4 "$r" ok
	# the cycle needs a suspend_stats/success rise (sleep-check's rc alone is not proof)
	touch "$t/nosusp"; echo 0 > "$al"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go nosus 1
	echo "$out" | grep -q 'FAIL suspend: sleep-check finished but suspend_stats/success did not rise (\([0-9]*\) -> \1)' && ! echo "$out" | grep -q 'PASS suspend' && echo "$out" | grep -q 'rc=1$' && r=ok || r=no; doha_expect suspend_needs_success_delta "$r" ok
	doha_expect nosus_alarm_rearmed "$(cat "$al")" 1003895
	rm -f "$t/nosusp"; echo 'suspend_stats' > "$t/adbfail"; rm -f "$t/sleepargs"
	SLEEP_CHECK=$t/sc SD_SUSPEND_MIN=7 go ssunread 1
	echo "$out" | grep -q "FAIL suspend: can't read /sys/power/suspend_stats/success" && [ ! -e "$t/sleepargs" ] && r=ok || r=no; doha_expect suspend_stats_unreadable_no_cycle "$r" ok
	rm -f "$t/adbfail"
	# a hanging sleep-check is killed by `timeout` and the deadline is re-armed
	printf '#!/bin/bash\nexec sleep 30\n' > "$t/schang"; chmod +x "$t/schang"; echo 0 > "$al"; st=$(date +%s)
	SD_SLEEP_TIMEOUT=2 SLEEP_CHECK=$t/schang SD_SUSPEND_MIN=7 go schang 1
	echo "$out" | grep -q 'FAIL suspend: sleep-check.sh timed out after 2 s' && [ $(( $(date +%s) - st )) -lt 25 ] && r=ok || r=no; doha_expect sleepcheck_timeout_kills "$r" ok
	doha_expect sleepcheck_timeout_rearmed "$(cat "$al")" 1003895
	# SD_SUSPEND_MIN must be a plain whole number (it is used in arithmetic)
	for bad in '1+1' 'x' '0' '' '12345' '$(id)'; do
		: > "$t/log"; SD_SUSPEND_MIN=$bad go badmin 1 2> /dev/null
		[ -z "$bad" ] && continue
		echo "$out" | grep -q 'rc=2$' && [ ! -s "$t/log" ] && r=ok || r="no ($bad)"; doha_expect "suspend_min_refused_$bad" "$r" ok
	done
	# card speed: an enumeration from before this run is SKIP, a fresh one PASS
	touch "$t/stale"; go stale1
	echo "$out" | grep -q 'SKIP speed: the card was enumerated at \[1\] before this run started' && ! echo "$out" | grep -q 'PASS speed' && echo "$out" | grep -q 'rc=0$' && r=ok || r=no; doha_expect speed_stale_is_skip "$r" ok
	rm -f "$t/stale"; go fresh1; echo "$out" | grep -q 'PASS speed: new ultra high speed SDR104' && r=ok || r=no; doha_expect speed_fresh_passes "$r" ok
	# a plain run writes only vfat/exfat/ext4; NTFS and unknown are SKIP with nothing written unless --any-fs
	for fs in fuseblk ntfs3 f2fs; do
		echo $fs > "$t/fstype"; go "fs_$fs"
		echo "$out" | grep -q "SKIP integrity: .*is '$fs', a plain run writes only vfat, exfat or ext4" && echo "$out" | grep -q 'rc=0$' && ! grep -qE 'head -c|mkdir|tee |rm -f' "$t/log" && r=ok || r=no; doha_expect "plain_run_refuses_$fs" "$r" ok
	done
	for fs in vfat exfat ext4; do
		echo $fs > "$t/fstype"; go "fs_ok_$fs"; echo "$out" | grep -q 'PASS integrity: 256 MB' && r=ok || r=no; doha_expect "plain_run_writes_$fs" "$r" ok
	done
	echo fuseblk > "$t/fstype"; go fs_any 0 0 DOHASCRATCH 1; echo "$out" | grep -q 'PASS integrity: 256 MB' && r=ok || r=no; doha_expect any_fs_flag_writes_ntfs "$r" ok
	rm -f "$t/fstype"
	# signals under nohup (HUP ignored at entry) and in the background: the file is still removed
	rm -f "$t/writing" "$t/rmed" "$t/wrote"; touch "$t/slow"; : > "$t/log"
	nohup bash "$0" run nohupHUP > "$t/sigout" 2>&1 & sp=$!
	for _ in $(seq 100); do [ -e "$t/writing" ] && break; sleep 0.1; done
	kill -HUP $sp; wait $sp; rm -f "$t/slow"
	[ -e "$t/rmed" ] && r=ok || r=no; doha_expect nohup_signal_HUP_cleans "$r" ok
	doha_expect int_default_called_in_run_and_selftest "$(grep -c '^\(selftest) \|run)\)\?	\?doha_int_default "\$@"' "$0")" 2
	PATH=$oldpath
	doha_refusal_case sd-check.sh "$0" run selftestrun
	rm -rf "$t"; doha_summary "sd-check.sh selftest"
}

case ${1:-} in
selftest) doha_int_default "$@"; sd_selftest; exit $? ;;
run)
	doha_int_default "$@"
	U="usage: $0 run <runname> [--suspend] [--any-fs] [--scratch-write [--scratch-label NAME]] | selftest"
	[ -n "${2:-}" ] || { echo "$U" >&2; exit 2; }
	run=$2; shift 2; susp=0 scr=0 lab=DOHASCRATCH anyfs=0
	while [ $# -gt 0 ]; do
		case $1 in
		--suspend) susp=1 ;;
		--any-fs) anyfs=1 ;;
		--scratch-write) scr=1 ;;
		--scratch-label) [[ ${2:-} =~ ^[A-Za-z0-9_-]{1,15}$ ]] || { echo "--scratch-label needs a plain name (A-Z a-z 0-9 _ -, up to 15 characters)" >&2; exit 2; }
			lab=$2; scr=1; shift ;;
		*) echo "$U" >&2; exit 2 ;;
		esac; shift
	done
	sd_run "$run" "$susp" "$scr" "$lab" "$anyfs"; exit $? ;;
*) echo "usage: $0 run <runname> [--suspend] [--any-fs] [--scratch-write [--scratch-label NAME]] | selftest" >&2; exit 2 ;;
esac
