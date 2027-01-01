#!/bin/bash
# Host selftest of recovery/doha-recovery-start.sh (doha_android#1080): the
# modem's partitions read-only, and the start counter in misc that ends a
# recovery which never finishes. misc and the partitions are plain files.
# Touches no phone. Run: bash mainline/android/tests/doha-recovery-start-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
script=${SCRIPT:-$here/../device/motorola/amogus_doha_mainline/recovery/doha-recovery-start.sh}
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'chmod -R u+w "$t"; rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/by"
cat > "$t/bin/blockdev" <<B
#!/bin/sh
echo "\$1 \${2##*/}" >> "$t/log"
case \$1 in
--setro) case \$2 in */\$NORO) exit 1 ;; esac; echo "\$2" >> "$t/ro" ;;
--getro) grep -qxF "\$2" "$t/ro" && echo 1 || echo 0 ;;
esac
B
printf '#!/bin/sh\necho "setprop $*" >> "%s/log"\n' "$t" > "$t/bin/setprop"
printf '#!/bin/sh\necho "sleep $*" >> "%s/log"\n' "$t" > "$t/bin/sleep"
chmod +x "$t/bin"/*
# misc: random bytes after the BCB, which must never change
head -c 1048576 /dev/urandom > "$t/orig"
misc=$t/by/misc
bcb() { # COMMAND [RECOVERY]: a fresh request over a zeroed struct, as Android writes it
	rm -f "$misc"; cp "$t/orig" "$misc"
	dd if=/dev/zero of="$misc" bs=2048 count=1 conv=notrunc 2> /dev/null
	printf %s "$1" | dd of="$misc" conv=notrunc 2> /dev/null
	printf "${2:-}" | dd of="$misc" bs=1 seek=64 conv=notrunc 2> /dev/null
}
run() { rm -f "$t/log" "$t/kmsg" "$t/ro"; : > "$t/log"; : > "$t/ro"
	PATH=$t/bin:$PATH NORO=${NORO:-none} DOHA_RSTART_BYNAME=$t/by DOHA_RSTART_KMSG=$t/kmsg sh "$script"; rc=$?; touch "$t/kmsg"; }
cnt() { tail -c +2048 "$misc" | head -c 1 | tr -d '\0'; }
head2k() { head -c 2047 "$misc" | sha256sum; }
tail_same() { cmp -s <(tail -c +2049 "$misc") <(tail -c +2049 "$t/orig") && echo same || echo changed; }
zero() { head -c 2048 "$misc" | tr -d '\0' | wc -c; }
reboots() { grep -c '^setprop sys.powerctl reboot,' "$t/log"; }

W='recovery\n--wipe_data\n--reason=x\n'
bcb boot-recovery "$W"; h=$(head2k); run
doha_expect locked "$(sed 's/.*\///' "$t/ro" | tr '\n' ' ')" "persist modemst1 modemst2 fsc fsg_a fsg_b "
doha_expect misc_not_locked "$(grep -c misc "$t/log")" 0
doha_expect start1 "$(cnt) $(reboots) $(tail_same)" "1 0 same"
doha_expect start1_request_kept "$(head2k)" "$h"
run; doha_expect start2 "$(cnt) $(reboots)" "2 0"
run; doha_expect start3 "$(cnt) $(reboots)" "3 0"
doha_expect start3_request_kept "$(head2k)" "$h"
run; doha_expect start4_cleared "$(zero) $(reboots) $(tail_same)" "0 1 same"
doha_expect start4_waits_for_init "$(tail -1 "$t/log")" "sleep 15"
doha_expect start4_says_why "$(grep -c 'never finished' "$t/kmsg")" 1
run; doha_expect after_clear_nothing "$(zero) $(reboots)" "0 0"
# recovery reached its menu after two starts and cleared it: a new request
# starts at 1 again
bcb boot-recovery "$W"; run; run; bcb boot-recovery "$W"; run
doha_expect new_request "$(cnt)" 1
for c in boot-fastboot boot-rescue; do bcb $c; run; doha_expect "$c" "$(cnt)" 1; done
# nothing asked for in misc, or another message: untouched
for c in '' bootonce-bootloader; do bcb "$c"; s=$(sha256sum < "$misc"); run; run; run; run
	doha_expect "untouched_${c:-empty}" "$(sha256sum < "$misc") $(reboots)" "$s 0"; done
# garbage in the count byte counts as a first start
bcb boot-recovery; printf x | dd of="$misc" bs=1 seek=2047 conv=notrunc 2> /dev/null; run
doha_expect garbage "$(cnt) $(reboots)" "1 0"
# misc that can't be written: never a restart (it would loop), recovery starts
if [ "$(id -u)" != 0 ]; then
	bcb boot-recovery; chmod 444 "$misc"; run
	doha_expect ro_first "$rc $(reboots) $(grep -c 'could not count' "$t/kmsg")" "0 0 1"
	bcb boot-recovery; printf 3 | dd of="$misc" bs=1 seek=2047 conv=notrunc 2> /dev/null; chmod 444 "$misc"; run
	doha_expect ro_limit "$rc $(reboots) $(grep -c 'could not clear' "$t/kmsg")" "0 0 1"
fi
rm -f "$misc"; run; doha_expect no_misc "$rc $(reboots)" "0 0"
bcb ''; NORO=fsc run; doha_expect lock_fails_said "$(grep -c 'fsc is NOT read-only' "$t/kmsg")" 1
doha_summary "doha-recovery-start.sh selftest"
