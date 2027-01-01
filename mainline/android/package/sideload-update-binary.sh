#!/system/bin/sh
# Installs the mainline image into slot B from LineageOS 24.0's recovery
# (adb sideload). Design and evidence: docs/mainline/PACKAGING.md section 8.
# Recovery runs this file as root:  update-binary <api> <status fd> <zip>
#
# LineageOS in slot A is never written. Order, so that an interrupted install
# still starts LineageOS: every check, hash the whole package, system_b (and
# vendor_b), read back, boot_b, read back, clear the (already empty) userdata
# header, and as the very last step make slot B active.
# Anything unexpected: stop with a message, exit 1.
#
# Rule for every check: a command that fails or prints less than asked must
# stop the install, never pass it. So: no comparison of two values that could
# both be empty, reads are counted, and the status of each stage is looked at.
#
# Two modes, chosen by the phone and never by the user:
#   install  LineageOS recovery (ro.boot.hardware=qcom) running from slot A.
#            /data must have been emptied by the user ("Format data").
#   update   mainline's own recovery (ro.boot.hardware=doha) running from slot
#            B: writes its own slot, keeps /data, no slot switch. Stops if the
#            new image can't use this /data (encrypted or not). Recovery itself
#            runs from its ramdisk, so it doesn't need what is overwritten.
#            It maps the logical partitions of system_b (dm-linear) before it
#            starts this. That blocks nothing here: writes and the read-back use
#            system_b itself, which has a page cache of its own (PACKAGING.md 8.4).
#
# Shell notes: recovery has mksh (32-bit arithmetic: byte offsets are only
# ever strings, given to dd) and toybox (no awk). Functions that can stop the
# install set a variable (H, HEX, U) instead of printing: 'die' inside $( )
# would only leave the subshell.
set -u

# Only for selftest-sideload.sh; never set in recovery.
T=${DOHA_SIDELOAD_TEST_ROOT:-}
BY=$T/dev/block/bootdevice/by-name
DISK=$T/dev/block/mmcblk0
TMP=$T/tmp/doha-mainline
SAVE=$T/tmp/doha-mainline-gpt
OUT=/proc/self/fd/${2:-1}
ZIP=${3:-}
WROTE=nothing

# Slot B's firmware must be a version mainline was tested with: what the
# bootloader chain and TrustZone load, and modem, bluetooth and dsp, which
# Android mounts (#1091: the image has no copy of their files). All of each
# partition: they are only ever mounted read only, so their hashes don't change
# (PACKAGING.md 8.6). The rest only has to be the same in both slots.
# The slot switch covers 26 pairs. Of the others vbmeta and dtbo are checked
# below, and boot, system and vendor are this image. Not compared: logo (a
# picture) and oem (Motorola's settings for its own Android; mainline doesn't
# use it, and it differs between the slots of a phone that works).
FW_TESTED="xbl xbl_config abl tz hyp rpm devcfg cmnlib cmnlib64 keymaster qupfw uefisecapp modem bluetooth dsp"
FW_OTHER="prov multiimgoem multiimgqti fsg"
ZEROS_8K=9f1dcbc35c350d6027f98be0f5c8b43b42ca52b7604459c0c42be3aa88913d47

say() {
	echo "ui_print $1" > "$OUT"
	echo "$1"
}
die() {
	say " "
	say "STOPPED: $1"
	shift
	for l in "$@"; do say "  $l"; done
	case $WROTE in
	nothing) say "Nothing was changed on this phone." ;;
	slotb|userdata)
		if [ $WROTE = slotb ]; then say "Only slot B was written. Slot A is still active:"
		else say "Only slot B and the start of the empty userdata were written."
			say "Slot A is still active:"; fi
		say "LineageOS starts as before (with empty data if you formatted it)." ;;
	update) say "Slot B is incomplete. Stay in recovery and install this package again." ;;
	switch) say "Which slot is active is NOT certain."
		say "Do NOT restart the phone or turn it off."
		say "First save the old partition table to a PC:"
		say "Advanced, Enable ADB, then: adb pull ${SAVE#"$T"}"
		say "Then ask for help, with those files at hand." ;;
	esac
	rm -rf "$TMP"
	exit 1
}

# --- helpers; each returns 1 when it could not do all it was asked ---
prop() { getprop "$1" 2>/dev/null; }
# digits <s>: a number of any length; is_num <s>: 1 to 9 digits, so it fits
# 32-bit arithmetic; is_sha <s>: 64 hex digits
digits() { case $1 in ''|*[!0-9]*) return 1 ;; esac; }
is_num() { digits "$1" && [ ${#1} -le 9 ]; }
is_sha() { case $1 in *[!0-9a-f]*) return 1 ;; esac; [ ${#1} = 64 ]; }
blk() { if [ -n "$T" ]; then [ -f "$1" ]; else [ -b "$1" ]; fi; }
# read_ok <bytes>: dd's exit code was 0 and it copied exactly that many bytes
# (sha256sum and od can't tell a read error from the end of the file)
read_ok() {
	[ "$(cat "$TMP/dd.rc" 2>/dev/null)" = 0 ] || return 1
	[ "$(sed -n 's/^\([0-9][0-9]*\) bytes.*/\1/p' "$TMP/dd.err" 2>/dev/null)" = "$1" ]
}
# rd <file> <byte offset> <bytes>: to stdout, result for read_ok
rd() {
	rm -f "$TMP/dd.rc" "$TMP/dd.err"
	dd if="$1" bs=1048576 iflag=skip_bytes,count_bytes skip="$2" count="$3" 2> "$TMP/dd.err"
	echo $? > "$TMP/dd.rc"
}
# read_sum <file> <byte offset> <bytes>: sha256 in H
read_sum() {
	H=
	digits "$3" && [ "$3" != 0 ] || return 1
	H=$(rd "$1" "$2" "$3" | sha256sum)
	H=${H%% *}
	read_ok "$3" && is_sha "$H"
}
# file_size <file>, part_size <partition>: in S
file_size() { S=$(stat -c %s "$1" 2>/dev/null); digits "$S" && [ "$S" != 0 ]; }
part_size() { S=$(blockdev --getsize64 "$BY/$1" 2>/dev/null); digits "$S" && [ "$S" != 0 ]; }
# part_sum <partition>: sha256 of all of it in H, or stop
part_sum() {
	blk "$BY/$1" || die "partition $1 is missing."
	part_size "$1" && read_sum "$BY/$1" 0 "$S" || die "partition $1 can't be read."
}
# bytes <file> <byte offset> <bytes>: into $TMP/bytes
bytes() {
	rd "$1" "$2" "$3" > "$TMP/bytes"
	read_ok "$3" && [ "$(stat -c %s "$TMP/bytes" 2>/dev/null)" = "$3" ]
}
# hex <file> <byte offset> <bytes>: in HEX, two digits a byte
hex() {
	HEX=
	bytes "$1" "$2" "$3" || return 1
	HEX=$(od -An -v -tx1 "$TMP/bytes" | tr -d ' \n')
	case $HEX in *[!0-9a-f]*) return 1 ;; esac
	[ ${#HEX} = $(($3 * 2)) ]
}
# num <hex>: little-endian number of 2, 4 or 8 bytes in U; 1 from 2^31 on
num() {
	case ${#1} in 4) set -- "${1}0000" ;; esac
	U=$(echo "$1" | sed -n 's/^\([0-9a-f][0-9a-f]\)\([0-9a-f][0-9a-f]\)\([0-9a-f][0-9a-f]\)\([0-7][0-9a-f]\)0*$/\4\3\2\1/p')
	[ ${#U} = 8 ] || return 1
	U=$((0x$U))
}
# at <file> <byte offset> <bytes>: that little-endian number in U
at() { hex "$1" "$2" "$3" && num "$HEX"; }
progress() { # <done> <total>
	pm=$(($1 * 1000 / $2)) # mksh32-ok: at most a few hundred steps
	[ "$pm" -lt 1000 ] || pm=999
	while [ ${#pm} -lt 3 ]; do pm=0$pm; done
	echo "set_progress 0.$pm" > "$OUT"
}
# man <key>: the lines of the manifest that start with <key>, without it
man() { sed -n "s/^$1 //p" "$TMP/manifest"; }

# fetch <entry> <file>: unpack one file of the package, or stop. unzip fails
# when the PC is gone, and also on a damaged package: then the whole package
# can still be read.
fetch() {
	unzip -p "$ZIP" "$1" > "$2" 2>/dev/null && return 0
	[ -n "$T" ] || echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
	read_sum "$ZIP" 0 "$ZSIZE" ||
		die "the connection to the PC was lost (the package can't be read)." \
			"Check the USB cable and sideload this package again."
	die "the package is damaged (${1##*/}), or this phone is out of memory." "Download it again."
}

bctl() { timeout 60 "$TMP/bootctl" "$@" 2>/dev/null; }

# --- partition table ---
# crc32 <file>: in CRC, as the 8 hex digits of its little-endian bytes. gzip
# ends with the CRC and the length of what it read; the length must match.
crc32() {
	CRC=
	file_size "$1" && cs=$S || return 1
	gzip -c < "$1" > "$TMP/gz" 2>/dev/null || return 1
	z=$(tail -c 8 "$TMP/gz" | od -An -v -tx1 | tr -d ' \n')
	[ ${#z} = 16 ] || return 1
	CRC=${z%????????}
	num "${z#????????}" && [ "$U" = "$cs" ]
}
# gpt_table <file> <header at> <entries at> <own LBA> <other LBA> <entries LBA>:
# one copy is valid. In ACT the slot whose boot partition has the active bit
# (byte 54 of the entry, 0x04): 0, 1, or nothing if that isn't exactly one.
gpt_table() {
	ACT=
	hex "$1" "$2" 92 || return 1
	h=$HEX
	case $h in 4546492050415254000001005c000000*) ;; *) return 1 ;; esac
	f() { echo "$h" | cut -c"$1"; }
	num "$(f 49-64)" && [ "$U" = "$4" ] && num "$(f 65-80)" && [ "$U" = "$5" ] &&
		num "$(f 145-160)" && [ "$U" = "$6" ] && [ "$(f 169-176)" = 80000000 ] || return 1
	num "$(f 161-168)" && [ "$U" -ge 4 ] && [ "$U" -le 128 ] || return 1
	count=$U
	# the header's CRC is made with zeros in its own field
	bytes "$1" "$2" 16 && cat "$TMP/bytes" > "$TMP/head" || return 1
	bytes /dev/zero 0 4 && cat "$TMP/bytes" >> "$TMP/head" || return 1
	bytes "$1" $(($2 + 20)) 72 && cat "$TMP/bytes" >> "$TMP/head" || return 1
	file_size "$TMP/head" && [ "$S" = 92 ] && crc32 "$TMP/head" && [ "$CRC" = "$(f 33-40)" ] || return 1
	bytes "$1" "$3" $((count * 128)) && crc32 "$TMP/bytes" && [ "$CRC" = "$(f 177-184)" ] || return 1
	od -An -v -tx1 -w128 "$TMP/bytes" | tr -d ' ' > "$TMP/entries"
	active_bit 61 && a=$BIT && active_bit 62 || return 1
	case $a$BIT in 40) ACT=0 ;; 04) ACT=1 ;; esac
}
# active_bit <61|62>: in BIT, 4 or 0, for boot_a or boot_b (names are UTF-16,
# 61 is "a"); exactly one entry must have that name
active_bit() {
	BIT=$(sed -n "s/^.\{108\}\([0-9a-f][0-9a-f]\)..62006f006f0074005f00${1}0*\$/\1/p" "$TMP/entries")
	[ ${#BIT} = 2 ] && BIT=$((0x$BIT & 4))
}
# gpt_read <dir>: reads both partition tables from the flash into <dir>; both
# must be valid by themselves. The active slot by each is in ACT1 and ACT2.
gpt_read() {
	ACT1= ACT2=
	n=$(cat "$T/sys/class/block/mmcblk0/size" 2>/dev/null)
	is_num "$n" && [ "$n" -gt 100 ] || return 1
	mkdir -p "$1" && blockdev --flushbufs "$DISK" 2>/dev/null || return 1
	dd if="$DISK" bs=512 count=34 of="$1/primary.bin" 2>/dev/null || return 1
	dd if="$DISK" bs=512 skip=$((n - 33)) count=33 of="$1/backup.bin" 2>/dev/null || return 1
	file_size "$1/primary.bin" && [ "$S" = 17408 ] || return 1
	file_size "$1/backup.bin" && [ "$S" = 16896 ] || return 1
	gpt_table "$1/primary.bin" 512 1024 1 $((n - 1)) 2 && a1=$ACT || return 1
	gpt_table "$1/backup.bin" 16384 0 $((n - 1)) 1 $((n - 33)) || return 1
	ACT1=$a1 ACT2=$ACT
}

# --- is /data empty? ---
# Read from the raw partitions: recovery's SELinux domain has no access to
# files in /data. Both functions stop when they can't read.
blank() { # <partition>: zeros, as after fastboot erase
	read_sum "$BY/$1" 0 8192 || die "$1 can't be read, so it is unknown if this phone holds data."
	[ "$H" = $ZEROS_8K ]
}
# userdata: f2fs as "Format data" leaves it. A used /data has thousands of
# files; a new one has 4 (root and three quota files) in both checkpoints.
data_empty() {
	u=$BY/userdata
	blank userdata && return 0
	hex "$u" 1024 4 || die "userdata can't be read."
	[ "$HEX" = 1020f5f2 ] || return 1
	at "$u" 1100 4 || return 1
	cp=$U
	[ "$cp" -ge 1 ] && [ "$cp" -le 100000 ] || return 1
	for b in "$cp" $((cp + 512)); do
		at "$u" $((b * 4096 + 148)) 4 && [ "$U" -ge 1 ] && [ "$U" -le 8 ] || return 1
	done
}
# /metadata: "Format data" also makes a new ext4 there, with 12 inodes in use.
# LineageOS adds more than 14 folders at each start. The count is in the
# superblock and in the (only) group descriptor.
metadata_empty() {
	m=$BY/metadata
	blank metadata && return 0
	hex "$m" 1080 2 || die "metadata can't be read."
	[ "$HEX" = 53ef ] || return 1
	at "$m" 1024 4 || return 1
	all=$U
	at "$m" 1040 4 && [ $((all - U)) -ge 0 ] && [ $((all - U)) -le 16 ] || return 1
	at "$m" 4110 2 && [ $((all - U)) -ge 0 ] && [ $((all - U)) -le 16 ]
}

# data_kind: how the /data of this phone is stored, in KIND: empty, plain or
# encrypted; or stop. vold keeps the key of an encrypted one in
# /data/unencrypted/key, the same sign recovery itself looks for
# (volume_manager/EmulatedVolume.cpp). Read-only for the kernel too, or f2fs
# would tidy up during a read-only mount. Recovery's own mount is used when
# there is one. Two ways of looking, so that one failing command can't hide a key.
data_kind() {
	KIND=empty
	! data_empty || return 0
	KIND= mounted= hidden= d=$T/data
	mounts=$(cat "$T/proc/mounts" 2>/dev/null) && [ -n "$mounts" ] || die "can't read what is mounted."
	case $mounts in *" /data f2fs "*) ;; *)
		d=$T/mnt/doha-userdata
		mkdir -p "$d" && blockdev --setro "$BY/userdata" 2>/dev/null &&
			mount -t f2fs -o ro,norecovery "$BY/userdata" "$d" 2>/dev/null && mounted=yes ;;
	esac
	if keys=$(ls "$d/unencrypted" 2>/dev/null); then
		case " $(echo $keys) " in *" key "*) KIND=encrypted ;; esac
	elif [ -e "$d/unencrypted" ]; then hidden=yes; fi
	[ ! -e "$d/unencrypted/key" ] || KIND=encrypted
	# init makes this folder in every /data at the first start
	[ -n "$KIND$hidden" ] || [ ! -d "$d/misc" ] || KIND=plain
	[ -z "$mounted" ] || umount "$d" 2>/dev/null || KIND=
	[ "$d" = "$T/data" ] || blockdev --setrw "$BY/userdata" 2>/dev/null || KIND=
	[ -n "$KIND" ] || die "can't see whether /data is encrypted." "Restart recovery and try again. If that doesn't help:" \
		"Factory reset, Format data. That erases EVERYTHING."
}

# write_part <partition>: its pieces, each checked again before it is written,
# then read back from the flash.
write_part() {
	while read -r id p off len sha; do
		[ "$p" = "$1" ] || continue
		fetch "mainline/data/$id" "$TMP/piece"
		read_sum "$TMP/piece" 0 "$len" && [ "$H" = "$sha" ] || die "$id can't be unpacked." "Restart recovery and try again."
		dd if="$TMP/piece" of="$BY/$p" bs=1048576 conv=notrunc,fsync oflag=seek_bytes seek="$off" 2>/dev/null ||
			die "writing $p failed."
		STEP=$((STEP + 1)); progress $STEP "$STEPS"
	done < "$TMP/all"
	# fsync above; this drops the kernel's copy, so the next reads are real
	sync && blockdev --flushbufs "$BY/$1" 2>/dev/null || die "$1 can't be read back."
	while read -r id p off len sha; do
		[ "$p" = "$1" ] || continue
		read_sum "$BY/$p" "$off" "$len" || die "$p can't be read back ($id)."
		[ "$H" = "$sha" ] ||
			die "$p does not hold what was written ($id)." "Try again; if it fails again the flash memory may be bad."
		STEP=$((STEP + 1)); progress $STEP "$STEPS"
	done < "$TMP/all"
}

echo "progress 1 0" > "$OUT"
say "Moto G8 Plus: mainline Android (alpha)"

# --- 1. checks: nothing is written ---
for c in unzip dd od sha256sum cut sed tr head tail grep cat stat gzip timeout blockdev sync mkdir mv rm chmod sleep getprop mount umount ls; do
	command -v $c > /dev/null || die "this recovery has no '$c'." "Use the recovery of LineageOS 24.0."
done
rm -rf "$TMP"
mkdir -p "$TMP" || die "can't write to $TMP."
[ -n "$ZIP" ] && [ -f "$ZIP" ] || die "no package to read."
file_size "$ZIP" || die "the connection to the PC was lost (no package size)."
ZSIZE=$S
fetch mainline/manifest "$TMP/manifest"
[ "$(head -n 1 "$TMP/manifest")" = "doha-mainline 2" ] && [ "$(tail -n 1 "$TMP/manifest")" = end ] ||
	die "the package is damaged (manifest)."
say "Version: $(man name)"

case $(prop ro.boot.hardware) in
qcom) MODE=install SLOT=_a CUR=0 MINBAT=$(man battery_install) ;;
doha) MODE=update SLOT=_b CUR=1 MINBAT=$(man battery_update) ;;
*) die "unknown recovery." "Use the recovery of LineageOS 24.0." ;;
esac
case $(prop ro.product.device) in
doha|amogus_doha|amogus_doha_mainline) ;;
*) die "this is not a Moto G8 Plus ($(prop ro.product.device))." ;;
esac
[ "$(prop ro.boot.device)" = doha ] || [ $MODE = update ] || die "the bootloader says this is '$(prop ro.boot.device)', not doha."
case $(prop ro.boot.hardware.sku) in
XT2019-*) ;;
*) [ $MODE = update ] || die "unknown model '$(prop ro.boot.hardware.sku)', expected XT2019." ;;
esac
if [ $MODE = install ]; then
	# There is no vbmeta.device_state: the bootloader leaves it out when vbmeta
	# has verification switched off, as LineageOS ships it. The verified boot
	# state is always there: orange means unlocked.
	# From the command line, because LineageOS can overwrite the property.
	tr ' ' '\n' < "$T/proc/cmdline" > "$TMP/cmdline" && [ -s "$TMP/cmdline" ] || die "can't read the kernel command line."
	[ "$(grep '^androidboot\.verifiedbootstate=' "$TMP/cmdline")" = androidboot.verifiedbootstate=orange ] ||
		die "the bootloader is locked."
	case $(prop ro.lineage.version) in
	24.*) ;;
	*) die "this recovery is not LineageOS 24.0 ($(prop ro.lineage.version))." "Update LineageOS first, then try again." ;;
	esac
fi
if [ "$(prop ro.boot.slot_suffix)" != $SLOT ]; then
	[ $MODE = install ] || die "mainline's recovery must run from slot B."
	[ "$(prop ro.boot.slot_suffix)" = _b ] || die "can't read which slot LineageOS runs from."
	die "LineageOS runs from slot B, and this image needs that slot." \
		"Sideload your LineageOS zip once more: it goes to slot A" \
		"(your data stays). Start LineageOS once, then come back."
fi

[ -d "$BY" ] || die "no partitions found."
blk "$DISK" || die "no $DISK."
for p in userdata metadata misc vbmeta_b dtbo_a dtbo_b; do blk "$BY/$p" || die "partition $p is missing."; done
for p in boot_b system_b vendor_b; do
	blk "$BY/$p" || die "partition $p is missing."
	want=$(man "size $p")
	digits "$want" || die "the package is damaged (size of $p)."
	part_size "$p" && [ "$S" = "$want" ] || die "partition $p has another size than expected."
	[ "$(blockdev --getro "$BY/$p")" = 0 ] || die "partition $p is read-only."
done

# 'adb reboot sideload-auto-reboot' restarts the phone after an error too, even
# one that needs attention first. Recovery keeps its arguments in misc.
bytes "$BY/misc" 64 768 && tr '\0' '\n' < "$TMP/bytes" > "$TMP/args" && file_size "$TMP/args" && [ "$S" = 768 ] ||
	die "can't read how recovery was started (misc)."
grep -q sideload_auto_reboot "$TMP/args"
case $? in
1) ;;
0) die "recovery would restart the phone by itself after this, even after an error." \
	"Start it with 'adb reboot sideload', or use the menu:" "Apply update, Apply from ADB." ;;
*) die "can't read how recovery was started (misc)." ;;
esac

# LineageOS (4.14): battery, bms. Mainline: pmi632-battery.
bat=
for s in battery bms pmi632-battery; do
	bat=$(cat "$T/sys/class/power_supply/$s/capacity" 2>/dev/null)
	is_num "$bat" && break
	bat=
done
[ -n "$bat" ] && is_num "$MINBAT" || die "can't read the battery level."
[ "$bat" -ge "$MINBAT" ] || die "the battery is at $bat%, $MINBAT% is needed." "Charge the phone, then try again."

fetch mainline/bootctl "$TMP/bootctl"
file_size "$TMP/bootctl" && read_sum "$TMP/bootctl" 0 "$S" && [ "$H" = "$(man bootctl)" ] || die "the package is damaged (bootctl)."
chmod 755 "$TMP/bootctl" || die "can't prepare bootctl."
[ "$(bctl get-number-slots)" = 2 ] && [ "$(bctl get-current-slot)" = $CUR ] && [ "$(bctl get-active-boot-slot)" = $CUR ] ||
	die "can't read the slots, or the other slot is already active." \
		"After another package was installed: restart recovery first." "Otherwise use the recovery of LineageOS 24.0."
# LineageOS must be able to start: it is the way back
if [ $MODE = install ]; then
	bctl is-slot-bootable 0 > /dev/null && bctl is-slot-marked-successful 0 > /dev/null ||
		die "slot A isn't marked as starting well." "Start LineageOS once first (it is your way back)," "then format data again and come back."
fi
# The HAL answers "slot 0" also when it can't read anything, so the partition
# table itself must say the same.
gpt_read "$TMP/gpt" && read_sum "$TMP/gpt/primary.bin" 1024 16384 && h1=$H &&
	read_sum "$TMP/gpt/backup.bin" 0 16384 && [ "$H" = "$h1" ] ||
	die "the partition table can't be read, is damaged, or its two copies differ." "Don't switch slots on this phone."
[ "$ACT1" = $CUR ] && [ "$ACT2" = $CUR ] || die "the partition table names another active slot than this recovery runs from." "Restart recovery and try again."

if [ $MODE = install ]; then
	data_empty && metadata_empty || die "this phone still has data." \
		"Mainline and LineageOS can't share it. In recovery choose" \
		"Factory reset, Format data: that erases EVERYTHING on the phone." \
		"Then sideload this package again."
else
	case $(man data) in plain|encrypted) ;; *) die "the package is damaged (data)." ;; esac
	data_kind
	[ $KIND = empty ] || [ $KIND = "$(man data)" ] || die "this version can't read the data on this phone." \
		"The data is $KIND, this version needs it $(man data)." \
		"Save what you want to keep first: restart the phone." \
		"Then, in recovery: Factory reset, Format data." \
		"That erases EVERYTHING on the phone. Don't start Android" \
		"after it, but sideload this package right away."
fi

say "Checking the firmware..."
found=
for p in $FW_TESTED $FW_OTHER; do
	part_sum "${p}_b"
	hb=$H
	if [ $MODE = install ]; then
		part_sum "${p}_a"
		[ "$H" = "$hb" ] || die "the firmware in slot A and B differs ($p)." \
			"Switching slots could make the phone unusable, so this stops here."
	fi
	case " $FW_TESTED " in *" $p "*) found="$found$p:$hb " ;; esac
done
# one manifest line per known version: all of it must match, not a mix
man fw > "$TMP/fw" || die "the package is damaged (firmware list)."
known=
while read -r l; do [ "$l " != "$found" ] || known=yes; done < "$TMP/fw"
if [ -z "$known" ]; then
	for f in $found; do
		grep -q "$f" "$TMP/fw" || die "unknown firmware version (${f%%:*})." "This image was only tested with: $(man fwname | tr '\n' ' ')"
	done
	die "the firmware is a mix of versions." "This image was only tested with: $(man fwname | tr '\n' ' ')"
fi
# vbmeta_b: verification switched off (as LineageOS ships it), rollback index
# 0. dtbo_b: LineageOS 24.0's, like slot A's. Neither is ever written here.
hex "$BY/vbmeta_b" 0 4 && f=$HEX && hex "$BY/vbmeta_b" 112 12 || die "vbmeta_b can't be read."
case $f$HEX in
41564230000000000000000000000002|41564230000000000000000000000003) ;;
*) die "slot B has no vbmeta of LineageOS." \
	"Sideload LineageOS 24.0 twice, starting it after each time," "so that both slots have it. Then try again." ;;
esac
if [ $MODE = install ]; then
	part_sum dtbo_a
	f=$H
	part_sum dtbo_b
	[ "$H" = "$f" ] || die "slot B has another dtbo than LineageOS in slot A." \
		"Sideload LineageOS 24.0 twice, starting it after each time," "so that both slots have it. Then try again."
fi

man chunk > "$TMP/all" || die "the package is damaged (list)."
COUNT=$(grep -c . "$TMP/all")
is_num "$COUNT" && [ "$COUNT" -gt 0 ] && [ "$COUNT" = "$(man chunks)" ] || die "the package is damaged (list)."
STEPS=$((COUNT * 3)) STEP=0 max=0 boot=
say "Checking the package (a few minutes)..."
while read -r id p off len sha; do
	case $p in system_b|vendor_b) ;; boot_b) boot=yes ;; *) die "the package names a partition it may not write ($p)." ;; esac
	digits "$off" && is_num "$len" && is_sha "$sha" || die "the package is damaged (list)."
	fetch "mainline/data/$id" "$TMP/piece"
	read_sum "$TMP/piece" 0 "$len" && [ "$H" = "$sha" ] || die "the package is damaged ($id)." "Download it again."
	STEP=$((STEP + 1)); progress $STEP $STEPS
done < "$TMP/all"
[ $STEP = "$COUNT" ] && [ -n "$boot" ] || die "the package is damaged (not every piece was checked)."

# Keep the partition table as it was, for the case that the switch goes wrong.
# One saved by an earlier run may be the only good one: never replace it.
if [ $MODE = install ]; then
	i=1
	while [ -e "$SAVE" ]; do i=$((i + 1)); SAVE=$T/tmp/doha-mainline-gpt-$i; done
	mv "$TMP/gpt" "$SAVE" && [ -s "$SAVE/primary.bin" ] && [ -s "$SAVE/backup.bin" ] || die "can't save the partition table in /tmp."
fi

# --- 2. slot B, boot_b last ---
say "Installing to slot B (a few minutes)..."
[ $MODE = install ] && WROTE=slotb || WROTE=update
write_part system_b
write_part vendor_b
write_part boot_b
[ $STEP = $STEPS ] || die "not every piece was written ($STEP of $STEPS steps)."

if [ $MODE = install ]; then
	# --- 3. userdata: empty (checked above). Zeros at the start make mainline
	# format it itself at the first start, as after 'fastboot erase userdata'.
	WROTE=userdata
	dd if=/dev/zero of="$BY/userdata" bs=1048576 count=8 conv=notrunc,fsync 2>/dev/null &&
		blockdev --flushbufs "$BY/userdata" 2>/dev/null && read_sum "$BY/userdata" 0 8192 && [ "$H" = $ZEROS_8K ] ||
		die "can't prepare userdata."

	# --- 4. slot switch: the boot HAL of this recovery, the same call that
	# ends every LineageOS update. No timeout: it must not be cut off.
	#
	# Nothing is written after it, also not to repair or undo a switch that
	# went wrong: the HAL doesn't check CRCs when it reads and makes new ones
	# when it writes, so a second switch could turn a damaged copy of the
	# partition table into one that looks valid. And going back doesn't
	# restore the old table (slot A loses its "successful" mark).
	# What happened is read from both copies on the flash, not from the
	# HAL's answers or exit code.
	say "Making slot B active..."
	WROTE=switch
	"$TMP/bootctl" set-active-boot-slot 1
	hal=$?
	sync && gpt_read "$TMP/after" || die "the partition table can't be read after the slot switch, or is damaged."
	case $ACT1-$ACT2 in
	1-1) [ $hal = 0 ] || say "(The slot switch reported error $hal, but it is complete.)" ;;
	0-0)
		WROTE=userdata
		die "the slot switch didn't happen (bootctl: $hal)." "It is safe to restart the phone, or to try again." ;;
	*) die "the slot switch is only half done (bootctl: $hal)." ;;
	esac
fi

echo "set_progress 1.0" > "$OUT"
rm -rf "$TMP"
say " "
say "Done. Choose 'Reboot system now'."
# An update replaces system, and with it any Google apps. They can't be added
# in this session: recovery has the old layout of the slot mapped, or is the
# recovery of slot A.
say "Google apps (MindTheGapps)? Then don't start Android yet, also"
say "after every update: choose Advanced, Reboot to recovery, and"
say "sideload them there."
if [ $MODE = install ]; then
	say "The first start takes a few minutes."
	say "If it doesn't start within 10 minutes, back to LineageOS:"
	say "hold Power + Volume down until the bootloader appears,"
	say "then on a PC:  fastboot erase userdata"
	say "               fastboot set_active a"
	say "               fastboot reboot"
fi
exit 0
