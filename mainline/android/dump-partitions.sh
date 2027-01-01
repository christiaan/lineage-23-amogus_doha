#!/bin/bash
# Backup of every partition of a doha except userdata, plus both copies of
# the partition table (#87 line 12).
# Only reads from the phone. There is no restore function here, on purpose.
#
# Usage: dump-partitions.sh --serial S [--i-have-the-owners-ok] <new-folder>
#
# The phone needs root adb: a recovery with "Enable ADB" (Advanced menu), or
# the test unit after `adb root`. S is the test unit; the daily-use Himax
# phone needs --i-have-the-owners-ok as well; any other serial is refused.
# <new-folder> must not exist or be empty. It holds the modem's IMEI and
# calibration data: keep it on an encrypted disk, never in a repo.
#
# Result: partitions/<name>.img.zst, gpt-primary.bin, gpt-backup.bin,
# partitions.txt (name, device, bytes), serial.txt, SHA256SUMS. Each file is
# read back on the PC (possibly from its page cache) and compared with the
# phone's own sha256; `check-backup` later is the better check of the disk.
# SHA256SUMS only gets its name when everything passed; until then it is
# SHA256SUMS.partial, which install-slotb.sh refuses. Check a finished backup
# with `install-slotb.sh check-backup`.
set -u -o pipefail
umask 077

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/doha-test.sh
. "$HERE/lib/doha-test.sh"
die() { echo "dump-partitions: $*" >&2; exit 1; }

SERIAL='' OK=0 OUT=''
while [ $# -gt 0 ]; do
	case $1 in
	--serial) shift; SERIAL=${1:-} ;;
	--i-have-the-owners-ok) OK=1 ;;
	-h|--help) sed -n '2,23p' "$0"; exit 0 ;;
	-*) die "unknown option $1" ;;
	*) [ -z "$OUT" ] || die "one folder only"; OUT=$1 ;;
	esac
	shift
done
[ -n "$SERIAL" ] || die "no --serial given"
[ -n "$OUT" ] || die "no output folder given"
if [ "$SERIAL" = "$DOHA_FORBIDDEN_SERIAL" ]; then
	[ "$OK" = 1 ] || { doha_serial "$SERIAL"; exit 2; }
else
	doha_serial "$SERIAL" || exit 2
	[ "$OK" = 0 ] || { echo "refusing: --i-have-the-owners-ok is only for the daily-use phone" >&2; exit 2; }
fi
if [ -e "$OUT" ]; then
	[ -d "$OUT" ] || die "$OUT exists and is not a folder"
	[ -z "$(ls -A "$OUT")" ] || die "$OUT is not empty: a backup is never written over another"
fi

ad() { adb -s "$SERIAL" "$@" < /dev/null; }
# In recovery adb's state is "recovery", on a running system "device".
adb devices 2> /dev/null | tr -d '\r' | awk -v s="$SERIAL" '$1 == s && ($2 == "device" || $2 == "recovery") { f = 1 } END { exit !f }' ||
	{ echo "refusing: $SERIAL is not attached with adb; no other phone is read" >&2; exit 2; }
[ "$(ad shell id -u | tr -d '\r')" = 0 ] ||
	die "adb isn't root: in recovery choose Advanced, Enable ADB (test unit on Android: adb root)"

# Names from the kernel's own partition list (sizes there are 512-byte units).
# shellcheck disable=SC2016
LIST='for u in /sys/class/block/mmcblk0p*/uevent; do n=; d=; while IFS="=" read -r k v; do case $k in PARTNAME) n=$v;; DEVNAME) d=$v;; esac; done < $u; read -r s < ${u%uevent}size; echo "part $n $d $s"; done; read -r s < /sys/class/block/mmcblk0/size; echo "disk $s"; echo "count $(grep -c "mmcblk0p[0-9]" /proc/partitions)"; echo end'
list=$(ad shell "$LIST" | tr -d '\r') || die "couldn't list the partitions"
[ "$(tail -n 1 <<< "$list")" = end ] || die "the partition list is cut off"
! grep -vE '^(part [A-Za-z0-9_]+ (block/)?mmcblk0p[0-9]+ [1-9][0-9]*|disk [1-9][0-9]*|count [1-9][0-9]*|end)$' <<< "$list" >&2 ||
	die "unexpected lines in the partition list (above)"
parts=$(awk '$1 == "part" { sub(/^block\//, "", $3); printf "%s %s %.0f\n", $2, $3, $4 * 512 }' <<< "$list" | sort)
disk=$(awk '$1 == "disk" { print $2 }' <<< "$list")
[ "$(wc -l <<< "$parts")" = "$(awk '$1 == "count" { print $2 }' <<< "$list")" ] || die "not every partition has a name: list incomplete"
dup=$(cut -d' ' -f1 <<< "$parts" | uniq -d); [ -z "$dup" ] || die "partition name used twice: $dup"
for n in userdata modemst1 modemst2 fsg_a fsg_b fsc persist boot_b modem_b; do
	grep -q "^$n " <<< "$parts" || die "no partition $n in the list: not the phone's eMMC?"
done

mkdir -p "$OUT/partitions" || die "can't create $OUT"
OUT=$(cd "$OUT" && pwd)
! git -C "$OUT" rev-parse --is-inside-work-tree > /dev/null 2>&1 || die "$OUT is inside a git repository: this data must never get into one"
need=$(awk '$1 != "userdata" { s += $3 } END { printf "%.0f", s }' <<< "$parts")
free=$(df -B1 --output=avail "$OUT" | tail -n 1 | tr -d ' ')
[ "$free" -ge "$need" ] || die "only $free bytes free in $OUT, up to $need needed"
printf '%s\n' "$parts" > "$OUT/partitions.txt"
printf '%s\n' "$SERIAL" > "$OUT/serial.txt"
{ date -u '+dumped %FT%TZ'; echo "slot $(ad shell getprop ro.boot.slot_suffix | tr -d '\r')"
	echo "bootloader $(ad shell getprop ro.boot.bootloader | tr -d '\r')"; } > "$OUT/info.txt"
S=$OUT/SHA256SUMS.partial; : > "$S"

# dump_one <name> <device> <bytes>: three tries, because a mounted partition
# can change between the copy and the phone's own sum.
dump_one() {
	local n=$1 dev=/dev/block/$2 size=$3 f=$OUT/partitions/$1.img.zst h p c try
	for try in 1 2 3; do
		if ad exec-out "dd if=$dev bs=1M 2>/dev/null" | zstd -q -T0 -f -o "$f"; then
			h=$(zstd -dcq "$f" | sha256sum | cut -d' ' -f1); c=$(zstd -dcq "$f" | wc -c)
			p=$(ad shell "sha256sum $dev" | tr -d '\r' | cut -d' ' -f1)
			if [ "$c" = "$size" ] && [ "$h" = "$p" ]; then
				echo "$h  $n.img" >> "$S"; echo "OK $n"; return 0
			fi
		fi
		echo "try $try: $n differs (PC ${c:-?} bytes ${h:-?}, phone $size bytes ${p:-?})" >&2
	done
	echo "MISMATCH $n"; return 1
}
# dump_gpt <file> <first sector> <sectors>
dump_gpt() {
	local cmd="dd if=/dev/block/mmcblk0 bs=512 skip=$2 count=$3 2>/dev/null" h p
	ad exec-out "$cmd" > "$OUT/$1"
	h=$(sha256sum < "$OUT/$1" | cut -d' ' -f1); p=$(ad shell "$cmd | sha256sum" | tr -d '\r' | cut -d' ' -f1)
	if [ "$h" = "$p" ] && [ "$(stat -c %s "$OUT/$1")" = $(($3 * 512)) ]; then
		echo "$h  $1" >> "$S"; echo "OK $1"; return 0
	fi
	echo "MISMATCH $1"; return 1
}

fail=0
dump_gpt gpt-primary.bin 0 34 || fail=1
dump_gpt gpt-backup.bin $((disk - 33)) 33 || fail=1
# modemst1/2 last: they change while a system with a modem runs
while read -r n d s; do
	dump_one "$n" "$d" "$s" || fail=1
done < <(grep -vE '^(userdata|modemst[12]) ' <<< "$parts"; grep -E '^modemst[12] ' <<< "$parts")
[ "$fail" = 0 ] || die "NOT COMPLETE: at least one partition doesn't match (above). Don't use $OUT, dump again into a new folder"
sync -f "$OUT"
mv "$S" "$OUT/SHA256SUMS" || die "couldn't finish $OUT"
echo "Complete: $(grep -c . "$OUT/SHA256SUMS") files in $OUT, all equal to the phone. Not included: userdata."
echo "Leave recovery through its menu (Advanced, Reboot to bootloader)."
