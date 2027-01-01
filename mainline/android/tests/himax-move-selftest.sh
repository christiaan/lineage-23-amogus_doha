#!/bin/bash
# Selftest for the move of the daily-use phone from its own ROM to mainline (#87 line
# 12): dump-partitions.sh, and install-slotb.sh
# with --i-have-the-owners-ok. No phone: fake adb and fastboot, a fake phone
# made of small files. The fake adb runs the real command text on those files.
# The refusals for the test unit's own install are in `install-slotb.sh selftest`.
set -u
A=$(cd "$(dirname "$0")/.." && pwd)
H=HIMAXUNIT1 U=TESTUNIT01
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; sed 's/^/     | /' "$T/o" | tail -n 6; fail=1; }
# ck <name> <condition as a command...>
ck() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }

FW='xbl xbl_config abl tz hyp rpm devcfg cmnlib cmnlib64 keymaster qupfw uefisecapp prov multiimgoem multiimgqti modem dsp bluetooth fsg'
mkphone() { # <dir> <seed for the unique partitions>
	local d=$1 i=0 n f; mkdir -p "$d/dev" "$d/proc" "$d/sys/class/block/mmcblk0"; : > "$d/proc/partitions"
	for n in $(for f in $FW boot dtbo vbmeta system vendor logo oem; do echo "${f}_a" "${f}_b"; done) modemst1 modemst2 fsc persist misc metadata userdata; do
		i=$((i + 1)); f=mmcblk0p$i; mkdir "$d/sys/class/block/$f"
		case $n in modemst*|persist|boot_*|system_*|misc) printf '%s %s' "$n" "$2" ;; fsc|multiimg*) ;; *) printf '%s' "$n" ;; esac > "$d/dev/$f"
		truncate -s 8192 "$d/dev/$f"
		printf 'MAJOR=259\nDEVNAME=%s\nDEVTYPE=partition\nPARTN=%s\nPARTNAME=%s\n' $f $i "$n" > "$d/sys/class/block/$f/uevent"
		echo 16 > "$d/sys/class/block/$f/size"; echo " 259 $i 8 $f" >> "$d/proc/partitions"; echo "$n $f" >> "$d/map"
	done
	truncate -s $((200 * 512)) "$d/dev/mmcblk0"; echo 200 > "$d/sys/class/block/mmcblk0/size"
	for i in 1 199; do printf 'EFI PART' | dd of="$d/dev/mmcblk0" bs=512 seek=$i conv=notrunc 2> /dev/null; done
}
dev() { echo "$T/phone/dev/$(awk -v n="$1" '$1 == n { print $2 }' "$T/phone/map")"; }
mkphone "$T/phone" himax; mkphone "$T/other" testunit
mkdir "$T/bin" "$T/img"
cat > "$T/bin/adb" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")"); echo "adb $*" >> "$t/calls"
[ "$1" = devices ] && { printf 'List of devices attached\n%s\t%s\n' "$(cat "$t/serial")" "$(cat "$t/state")"; exit 0; }
[ "$1 $2" = "-s $(cat "$t/serial")" ] || { echo "error: device not found" >&2; exit 1; }
shift 2; how=$1; shift
case $how:$* in
shell:id*) cat "$t/uid"; exit ;;
shell:getprop\ ro.crypto.state) echo unsupported; exit ;;
shell:getprop*) echo x; exit ;;
get-state:) cat "$t/state"; exit ;;
root:|reboot:bootloader|wait-for-device:) exit ;;
esac
p=$t/phone
c=$(sed "s#/dev/block/#$p/dev/#g; s#/sys/class#$p/sys/class#g; s#/proc/#$p/proc/#g" <<< "$*")
if [ $how = exec-out ] && [ -e "$t/corrupt" ] && [[ $* == *"/$(cat "$t/corrupt") "* ]]; then bash -c "$c" | sed 's/./X/'; exit; fi
bash -c "$c"
FAKE
cat > "$T/bin/fastboot" <<'FAKE'
#!/bin/bash
t=$(dirname "$(dirname "$0")"); echo "$*" >> "$t/calls"
case "$*" in
devices) [ -e "$t/nodev" ] || printf '%s\tfastboot\n' "$(cat "$t/serial")" ;;
*current-slot) echo "current-slot: ${FAKE_SLOT:-b}" >&2 ;;
*battery-voltage) echo "battery-voltage: ${FAKE_MV:-4100}" >&2 ;;
*partition-size:boot_b) echo "partition-size:boot_b: ${FAKE_SIZE:-0x4000000}" >&2 ;;
*slot-unbootable:b) echo "slot-unbootable:b: ${FAKE_UNB:-no}" >&2 ;;
*slot-successful:b) echo "slot-successful:b: no" >&2 ;;
*slot-retry-count:b) echo "slot-retry-count:b: ${FAKE_TRIES:-7}" >&2 ;;
*getvar*) echo "slot-x: fake" >&2 ;;
*"${FAKE_FAIL:-none-fails}"*) echo "FAILED (remote: 'fake')" >&2; exit 1 ;;
*) echo OKAY >&2 ;;
esac
FAKE
chmod +x "$T/bin/adb" "$T/bin/fastboot"; export PATH="$T/bin:$PATH"
python3 -I "$(dirname "$0")/fake-bootimg.py" "$T/img/boot.img" 'x androidboot.slot_suffix=_b y'
echo s > "$T/img/super_system.img"; echo v > "$T/img/super_vendor.img"
reset() { echo $H > "$T/serial"; echo recovery > "$T/state"; echo 0 > "$T/uid"; rm -f "$T/nodev" "$T/corrupt"; : > "$T/calls"; }
no_call() { [ ! -s "$T/calls" ]; }
said() { grep -q -- "$1" "$T/o"; }

# ---- dump-partitions.sh -----------------------------------------------------
dump() { "$A/dump-partitions.sh" "$@" > "$T/o" 2>&1; }
refused() { [ "$rc" != 0 ] && said "$1"; }
reset; dump --serial $H "$T/b0"; rc=$?
ck "dump: daily-use phone without the owner's ok refused, no call" eval 'refused daily-use && no_call && [ ! -e "$T/b0" ]'
reset; dump --serial OTHER1 --i-have-the-owners-ok "$T/b0"; rc=$?; ck "dump: unknown serial refused" eval 'refused refusing && no_call'
reset; dump --serial $U --i-have-the-owners-ok "$T/b0"; rc=$?; ck "dump: the ok option with the test unit refused" eval 'refused only && no_call'
reset; dump "$T/b0"; rc=$?; ck "dump: no serial refused" eval 'refused "no --serial" && no_call'
mkdir "$T/full"; touch "$T/full/x"; reset; dump --serial $H --i-have-the-owners-ok "$T/full"; rc=$?
ck "dump: folder that isn't empty refused, no call" eval 'refused "not empty" && no_call'
reset; echo $U > "$T/serial"; dump --serial $H --i-have-the-owners-ok "$T/b0"; rc=$?
ck "dump: only another phone attached refused" eval 'refused "not attached" && ! grep -q -- "-s" "$T/calls"'
reset; echo 2000 > "$T/uid"; dump --serial $H --i-have-the-owners-ok "$T/b0"; rc=$?; ck "dump: no root adb refused" eval 'refused "Enable ADB" && [ ! -e "$T/b0" ]'
reset; mkdir "$T/git"; git -C "$T/git" init -q; dump --serial $H --i-have-the-owners-ok "$T/git/b"; rc=$?
ck "dump: folder in a git repository refused" refused "git repository"
reset; awk '$1 == "tz_b" { print $2 }' "$T/phone/map" > "$T/corrupt"; dump --serial $H --i-have-the-owners-ok "$T/b1"; rc=$?
ck "dump: a partition that differs: not complete, no SHA256SUMS" eval 'refused "NOT COMPLETE" && said "MISMATCH tz_b" && [ ! -e "$T/b1/SHA256SUMS" ]'
reset; dump --serial $H --i-have-the-owners-ok "$T/bk"; rc=$?
ck "dump: complete" eval '[ $rc = 0 ] && [ "$(wc -l < "$T/bk/SHA256SUMS")" = $(($(wc -l < "$T/phone/map") + 1)) ] && [ ! -e "$T/bk/SHA256SUMS.partial" ]'
ck "dump: userdata not read" eval '! grep -q "$(awk "/^userdata/ { print \$2 }" "$T/phone/map")\b" "$T/calls" && ! ls "$T/bk/partitions" | grep -q userdata'
ck "dump: nothing written on the phone" eval '! grep -Eq "of=|\brm\b|erase|flash|reboot|push|remount|mount|adb root" "$T/calls" && ! sed "s#2>/dev/null##g" "$T/calls" | grep -q ">"'
mv "$T/phone" "$T/himax"; mv "$T/other" "$T/phone"; reset; echo $U > "$T/serial"; echo device > "$T/state"
dump --serial $U "$T/ref"; rc=$?; ck "dump: test unit needs no option" [ $rc = 0 ]
mv "$T/phone" "$T/other"; mv "$T/himax" "$T/phone"
R=$T/ref/SHA256SUMS

# ---- install-slotb.sh on the daily-use phone --------------------------------
# In-process, with the fake phone's own dtbo and vbmeta sums and typed answers
# from stdin; the script takes neither from the environment.
D1=$(sha256sum < "$(dev dtbo_b)" | cut -d' ' -f1) D2=$(head -c 4096 "$(dev vbmeta_b)" | sha256sum | cut -d' ' -f1)
inst() { # answers on stdin
	D1=$D1 D2=$D2 bash -c 's=$1; shift; . "$s"; TESTMODE=1; ROM_DTBO=$D1; ROM_VBMETA=$D2; main_install "$@"' st "$A/install-slotb.sh" "$@" > "$T/o" 2>&1
}
writes() { grep -v '^adb.* reboot bootloader$' "$T/calls" | grep -Ecq '(^| )(flash|set_active|reboot|erase|format|oem|boot|continue)( |$)'; }
O=(--serial $H --i-have-the-owners-ok) B=(--backup "$T/bk" --fw-reference "$R") P=(--battery-pct 90)
order() { grep -v "^adb" "$T/calls" | grep -oE '(erase [a-z]+|flash [a-z_]+|set_active [ab]|reboot)( |$)' | sed 's/ $//' | tr '\n' ,; }
no_write() { [ "$rc" != 0 ] && ! writes && said "$1"; }

for m in install update return check-backup; do
	reset; [ $m = install ] && w=() || w=($m)
	"$A/install-slotb.sh" "${w[@]}" --serial $H "${B[@]}" "$T/img" > "$T/o" 2>&1; rc=$?
	ck "$m: daily-use phone without the option refused (exit 2), no call" eval '[ $rc = 2 ] && no_call && said "never touched"'
done
reset; OWNERS_OK=1 HIMAX=1 "$A/install-slotb.sh" --serial $H "${B[@]}" "$T/img" > "$T/o" 2>&1; rc=$?; ck "option from the environment changes nothing" eval '[ $rc = 2 ] && no_call'
reset; inst --serial OTHER1 --i-have-the-owners-ok "${B[@]}" "$T/img" < /dev/null; rc=$?; ck "unknown serial with the option refused" eval '[ $rc = 2 ] && no_call'
reset; inst --i-have-the-owners-ok "$T/img" < /dev/null; rc=$?; ck "option without the phone's serial refused" eval 'refused only && no_call'
reset; inst "${B[@]}" "$T/img" < /dev/null; rc=$?; ck "test unit: --backup doesn't replace its own checks" eval 'refused only && no_call'
reset; inst return "${O[@]}" --go < /dev/null; rc=$?; ck "return refused on this phone" eval 'refused "no .return." && no_call'
reset; inst "${O[@]}" "${B[@]}" --fw-hashes "$R" "$T/img" < /dev/null; rc=$?; ck "--fw-hashes refused on this phone" eval 'refused fw-reference && no_call'
reset; inst "${O[@]}" "${B[@]}" "$T/img" < /dev/null; rc=$?; ck "dry run: plan, backup checked, no call" eval '[ $rc = 0 ] && no_call && said "Dry run" && said "Backup complete" && ! said "set_active b"'
reset; inst check-backup "${O[@]}" "${B[@]}" < /dev/null; rc=$?; ck "check-backup: passes, no call" eval '[ $rc = 0 ] && no_call && said "19 partitions"'
reset; inst check-backup --serial $U --backup "$T/ref" --fw-reference "$R" < /dev/null; rc=$?; ck "check-backup on a dump of the test unit" eval '[ $rc = 0 ] && no_call'
reset; "$A/install-slotb.sh" "${O[@]}" "${B[@]}" "$T/img" > "$T/o" 2>&1; rc=$?; ck "dtbo_b and vbmeta_b that aren't its own ROM's refused" eval 'refused "dtbo_b is not" && said "vbmeta_b is not" && no_call'

# each broken backup or reference: --go refuses without a write
badbk() { # <name> <expected text> <command run in a copy of the backup>
	rm -rf "$T/c"; cp -r "$T/bk" "$T/c"; cp "$R" "$T/r"; ( cd "$T/c" && eval "$3" ); reset
	inst "${O[@]}" --go "${P[@]}" --backup "$T/c" --fw-reference "$T/r" "$T/img" <<< ERASE; rc=$?
	ck "backup: $1 refused" eval "no_write '$2' && no_call"
}
# reimage <name>: new content from stdin, sum updated: only the content check can catch it
reimage() { zstd -q -f -o "partitions/$1.img.zst"; sed -i "s/^.*  $1.img\$/$(zstd -dcq "partitions/$1.img.zst" | sha256sum | cut -d' ' -f1)  $1.img/" SHA256SUMS; }
badbk "folder missing" "no backup folder" 'rm -rf "$T/c"'
badbk "unfinished dump" unfinished 'mv SHA256SUMS SHA256SUMS.partial'
badbk "of another phone" "is the backup of" "echo $U > serial.txt"
badbk "without a serial" "whose backup" 'rm serial.txt'
badbk "changed image" "tz_a: the image" 'echo x | zstd -q -f -o partitions/tz_a.img.zst'
badbk "image missing" "persist: no image" 'rm partitions/persist.img.zst'
for n in modemst1 modemst2 fsg_b fsc persist; do badbk "$n not listed" "$n is missing" "sed -i '/  $n.img/d' SHA256SUMS"; done
badbk "partition gone from both lists" "logo_a is missing" "sed -i '/logo_a/d' SHA256SUMS partitions.txt"
badbk "modemst1 all zeros" "modemst1 is empty" 'head -c 8192 /dev/zero | reimage modemst1'
badbk "persist all FF" "persist is empty" "head -c 8192 /dev/zero | tr '\\\\000' '\\\\377' | reimage persist"
badbk "short image" "modemst2: not the size" 'echo x | reimage modemst2'
badbk "GPT missing" "gpt-primary.bin is missing" 'rm gpt-primary.bin'
badbk "GPT empty" "gpt-backup.bin is missing" ': > gpt-backup.bin'
badbk "GPT without a table" "not a partition table" 'head -c 17408 /dev/zero > gpt-primary.bin; sed -i "s/^.*  gpt-primary.bin/$(sha256sum < gpt-primary.bin | cut -d" " -f1)  gpt-primary.bin/" SHA256SUMS'
badbk "damaged list" "not .<sha256>" 'echo garbage >> SHA256SUMS'
badbk "last file damaged, list without a final newline" "modemst2: the image doesn.t match" 'n=$(tail -n 1 SHA256SUMS | cut -d" " -f3); echo x | zstd -q -f -o "partitions/$n.zst"; truncate -s -1 SHA256SUMS'
badbk "firmware missing in the reference" "tz_b is missing in the reference" 'sed -i "/  tz_b.img/d" "$T/r"'
badbk "firmware missing in the backup" "tz_b is missing in the backup" 'sed -i "/  tz_b.img/d" SHA256SUMS "$T/r"; sed -i "/^tz_b/d" partitions.txt'
badbk "firmware of slot B that differs" "abl_b differs" 'echo old | cat - /dev/zero | head -c 8192 | reimage abl_b'
badbk "unknown partition in slot B" "newfw_b: a partition" 'sed -n "s/tz_b.img/newfw_b.img/p" "$T/r" >> "$T/r"; sed -n "s/tz_b.img/newfw_b.img/p" SHA256SUMS >> SHA256SUMS; sed -n "s/^tz_b /newfw_b /p" partitions.txt >> partitions.txt; cp partitions/tz_b.img.zst partitions/newfw_b.img.zst'
badbk "reference from the same phone" "the other phone" 'cp SHA256SUMS "$T/r"'
badbk "empty reference" "no readable list" ': > "$T/r"'
rm -rf "$T/c"; cp -r "$T/bk" "$T/c"; ( cd "$T/c" && echo old | cat - /dev/zero | head -c 8192 | reimage abl_a ); reset
inst "${O[@]}" --backup "$T/c" --fw-reference "$R" "$T/img" < /dev/null; rc=$?; ck "older firmware in slot A is accepted" [ $rc = 0 ]

G=("${O[@]}" "${B[@]}" "${P[@]}" --go)
reset; inst "${O[@]}" --go "${P[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go without a backup refused" no_write "no --backup"
reset; touch "$T/nodev"; inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go, phone not in fastboot refused" no_write "not attached"
reset; FAKE_SLOT=a inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go with slot a active refused" no_write "expected b"
reset; FAKE_UNB=yes inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go with slot b unbootable refused" no_write unbootable
reset; FAKE_SIZE=0x10 inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go with a boot.img too large refused" no_write larger
reset; FAKE_MV=3800 inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "--go with a low battery refused" no_write "below 3900"
reset; inst "${O[@]}" "${B[@]}" --go --battery-pct 79 "$T/img" <<< ERASE; rc=$?; ck "--go at 79% refused" no_write "below 80"
for w in install yes erase ''; do reset; inst "${G[@]}" "$T/img" <<< "$w"; rc=$?; ck "--go, typed '$w': no write" no_write "not confirmed"; done
reset; inst "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "--yes doesn't answer the erase" eval 'no_write "not confirmed" && said "2FA"'
reset; D1=$D1 D2=$D2 bash -c 's=$1; shift; . "$s"; ROM_DTBO=$D1; ROM_VBMETA=$D2; main_install "$@"' st "$A/install-slotb.sh" "${G[@]}" --yes "$T/img" <<< ERASE > "$T/o" 2>&1; rc=$?
ck "--yes without a terminal: no write" no_write "interactive terminal"
reset; inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "update before the install refused (slot b is still its own ROM)" no_write "may still hold"
for f in "erase userdata" "flash system_b" "flash vendor_b" "flash boot_b"; do
	reset; FAKE_FAIL=$f inst "${G[@]}" "$T/img" <<< ERASE; rc=$?
	ck "'$f' fails: stops there, no reboot, no note" eval '[ $rc != 0 ] && [[ "$(order)" == *"$f," ]] && [ ! -e "$T/bk/mainline-installed.txt" ] && said "same command again"'
done
reset; FAKE_TRIES=0 inst "${G[@]}" "$T/img" <<< ERASE; rc=$?; ck "no tries left after the flash: no reboot" eval '[ $rc != 0 ] && ! grep -q reboot "$T/calls"'
reset; inst "${G[@]}" "$T/img" <<< ERASE; rc=$?
ck "--go: erase, super, boot_b, reboot; no set_active" eval '[ $rc = 0 ] && [ "$(order)" = "erase userdata,flash system_b,flash vendor_b,flash boot_b,reboot," ] && ! grep -Eq "dtbo|vbmeta|misc|_a " "$T/calls" && ! grep "^-s" "$T/calls" | grep -qv "^-s $H "'
# mainline runs, nothing asked for in misc (install-slotb.sh reads it first, #1080)
live() { reset; echo device > "$T/state"; mkdir -p "$T/phone/dev/by-name"; ln -sf "$(dev misc)" "$T/phone/dev/by-name/misc"; dd if=/dev/zero of="$(dev misc)" bs=2048 count=1 conv=notrunc 2> /dev/null; }
reset; inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "update without a running Android refused" no_write "can't read the bootloader message"
live; printf 'boot-recovery' | dd of="$(dev misc)" conv=notrunc 2> /dev/null; inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "update with a recovery request in misc refused" no_write "holds a request"
live; inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?
ck "update after the install: /data kept" eval '[ $rc = 0 ] && [ "$(order)" = "flash system_b,flash vendor_b,flash boot_b,reboot," ]'
live; FAKE_SLOT=a inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "update with slot a active refused" no_write "must be b"
sed -i '/  tz_b.img/d' "$R"; reset; inst update "${G[@]}" --yes "$T/img" < /dev/null; rc=$?; ck "update keeps the firmware check" no_write "tz_b is missing"
[ $fail = 0 ] && echo "selftest passed" || { echo "selftest FAILED"; exit 1; }
