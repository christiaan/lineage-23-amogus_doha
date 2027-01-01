#!/bin/bash
# Desk checks of a partition backup made by dump-partitions.sh, for
# install-slotb.sh on the daily-use phone (#87 line 12).
# SOURCE it; no function here calls a phone.
# Each prints what is wrong and returns 1. Anything missing or unknown is a
# refusal: the IMEI and calibration data in this backup exist nowhere else.

# Every partition of slot B that the bootloader chain, TrustZone, the DSPs and
# the modem load; the rest of slot B is OS or decoration.
BK_FW='xbl xbl_config abl tz hyp rpm devcfg cmnlib cmnlib64 keymaster qupfw uefisecapp prov multiimgoem multiimgqti modem dsp bluetooth fsg'
BK_NOT_FW='boot dtbo vbmeta system vendor logo oem'
# Unique to one phone. fsc isn't in BK_NONZERO: it is all zeros on the test unit.
BK_UNIQUE='modemst1 modemst2 fsg_a fsg_b fsc persist'
BK_NONZERO='modemst1 modemst2 fsg_a fsg_b persist'

# bk_list_ok <SHA256SUMS>: only well-formed lines, no name twice
bk_list_ok() {
	local f=$1 d
	[ -f "$f" ] && [ -r "$f" ] && [ -s "$f" ] || { echo "no readable list $f"; return 1; }
	if grep -qvE '^[0-9a-f]{64}  [A-Za-z0-9_.-]+$' "$f"; then echo "$f has lines that are not '<sha256>  <file>'"; return 1; fi
	d=$(awk '{ print $2 }' "$f" | sort | uniq -d | tr '\n' ' ')
	[ -z "$d" ] || { echo "$f lists twice: $d"; return 1; }
}
# bk_sum <list> <file>: its sum, empty if not listed
bk_sum() { awk -v n="$2" '$2 == n { print $1 }' "$1"; }

# bk_serial <dir> <serial>
bk_serial() {
	local s; s=$(cat "$1/serial.txt" 2> /dev/null)
	[ -n "$s" ] || { echo "$1 has no serial.txt: whose backup is it?"; return 1; }
	[ "$s" = "$2" ] || { echo "$1 is the backup of $s, not of $2"; return 1; }
}

# bk_fw <dir> <reference list>: firmware of slot B in the backup = reference
bk_fw() {
	local l=$1/SHA256SUMS r=$2 n a b bad=0
	bk_list_ok "$l" || return 1; bk_list_ok "$r" || return 1
	for n in $BK_FW; do
		a=$(bk_sum "$l" "${n}_b.img"); b=$(bk_sum "$r" "${n}_b.img")
		if [ -z "$a" ]; then echo "${n}_b is missing in the backup's list"; bad=1
		elif [ -z "$b" ]; then echo "${n}_b is missing in the reference list"; bad=1
		elif [ "$a" != "$b" ]; then echo "${n}_b differs from the reference"; bad=1; fi
	done
	for n in $(awk '{ print $2 }' "$l" "$r" | sed -n 's/_b\.img$//p' | sort -u); do
		case " $BK_FW $BK_NOT_FW " in *" $n "*) ;; *) echo "${n}_b: a partition this check doesn't know"; bad=1 ;; esac
	done
	return $bad
}

# bk_other_phone <dir> <reference list>: a reference made from the same phone
# would make bk_fw pass whatever slot B holds.
bk_other_phone() {
	local n
	for n in modemst1 modemst2 persist; do
		if [ "$(bk_sum "$1/SHA256SUMS" $n.img)" = "$(bk_sum "$2" $n.img)" ]; then
			echo "the reference has the same $n as the backup (or neither has it): it must be the other phone's list"; return 1
		fi
	done
}

# bk_verify <dir> <serial> <reference list>: complete and readable now
bk_verify() {
	local d=$1 l=$1/SHA256SUMS r=$3 n s size bad=0
	[ -d "$d" ] || { echo "no backup folder $d"; return 1; }
	[ ! -e "$l.partial" ] || { echo "$d is an unfinished dump (SHA256SUMS.partial)"; return 1; }
	bk_serial "$d" "$2" || return 1
	bk_list_ok "$l" || return 1; bk_list_ok "$r" || return 1
	[ -s "$d/partitions.txt" ] || { echo "no $d/partitions.txt"; return 1; }
	if grep -qvE '^[A-Za-z0-9_]+ mmcblk0p[0-9]+ [1-9][0-9]*$' "$d/partitions.txt"; then echo "$d/partitions.txt has unexpected lines"; return 1; fi
	for n in $BK_UNIQUE $(awk '{ print $1 }' "$d/partitions.txt") $(awk '{ print $2 }' "$r" | sed -n 's/\.img$//p'); do
		[ "$n" = userdata ] || [ -n "$(bk_sum "$l" "$n.img")" ] || { echo "$n is missing in the backup"; bad=1; }
	done
	[ $bad = 0 ] || return 1
	while read -r s n || [ -n "$s" ]; do
		case $n in
		gpt-primary.bin|gpt-backup.bin) continue ;;
		*.img) ;;
		*) echo "unexpected file $n in $l"; bad=1; continue ;;
		esac
		n=${n%.img}; size=$(awk -v n="$n" '$1 == n { print $3 }' "$d/partitions.txt")
		if [ ! -s "$d/partitions/$n.img.zst" ]; then echo "$n: no image file"; bad=1
		elif [ "$(zstd -dcq "$d/partitions/$n.img.zst" 2> /dev/null | sha256sum | cut -d' ' -f1)" != "$s" ]; then echo "$n: the image doesn't match SHA256SUMS"; bad=1
		elif [ -z "$size" ] || [ "$(zstd -dcq "$d/partitions/$n.img.zst" | wc -c)" != "$size" ]; then echo "$n: not the size of the partition"; bad=1; fi
	done < "$l"
	for n in $BK_NONZERO; do
		[ "$(zstd -dcq "$d/partitions/$n.img.zst" 2> /dev/null | LC_ALL=C tr -d '\000\377' | head -c 1 | wc -c)" = 1 ] || { echo "$n is empty (only 00 or FF bytes)"; bad=1; }
	done
	bk_gpt "$d" gpt-primary.bin 17408 512 || bad=1
	bk_gpt "$d" gpt-backup.bin 16896 16384 || bad=1
	return $bad
}
# bk_gpt <dir> <file> <bytes> <offset of the GPT header>
bk_gpt() {
	local f=$1/$2 s; s=$(bk_sum "$1/SHA256SUMS" "$2")
	[ -n "$s" ] && [ -s "$f" ] || { echo "$2 is missing"; return 1; }
	[ "$(sha256sum < "$f" | cut -d' ' -f1)" = "$s" ] || { echo "$2 doesn't match SHA256SUMS"; return 1; }
	[ "$(stat -c %s "$f")" = "$3" ] && [ "$(tail -c +$(($4 + 1)) "$f" | head -c 8 | tr -d '\0')" = 'EFI PART' ] || { echo "$2 is not a partition table"; return 1; }
}

# bk_rom_slot_b <dir> <dtbo sha256> <vbmeta sha256>: dtbo_b and vbmeta_b are
# the files the desk check was done with. vbmeta.img is 4096 bytes, the
# partition is larger and keeps older bytes behind it.
bk_rom_slot_b() {
	local bad=0
	[ "$(bk_sum "$1/SHA256SUMS" dtbo_b.img)" = "$2" ] || { echo "dtbo_b is not the one of the phone's own ROM"; bad=1; }
	[ "$(zstd -dcq "$1/partitions/vbmeta_b.img.zst" 2> /dev/null | head -c 4096 | sha256sum | cut -d' ' -f1)" = "$3" ] || { echo "vbmeta_b is not the one of the phone's own ROM"; bad=1; }
	return $bad
}
