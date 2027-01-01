#!/bin/sh
# Host test of the saved-level logic of doha_battery.sh (doha_android#302).
# Fake sysfs tree in a temp dir, script run through the DOHA_* overrides.
# Usage: sh mainline/tests/doha_battery-test.sh   (exit 0 = all passed)
S=$(cd "$(dirname "$0")/.." && pwd)/android/device/motorola/amogus_doha_mainline/rootdir/doha_battery.sh
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
export DOHA_BAT_FILE=$T/data/level DOHA_BAT_SYSFS=$T/cc_saved \
    DOHA_RTC_SYSFS=$T/rtc DOHA_BOOTID=$T/boot_id
pass=0; fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }
reset() { rm -rf "$T/data" "$T/cc_saved" "$T/cc_full" "$T/rtc" "$T/boot_id"; }
# fake attribute with the driver's write-once rule: the first write wins
# (a second one would be -EBUSY); we only record the first value.
fake() { echo "$1" > "$T/cc_saved"; }
run() { sh "$S" "$1" 2> /dev/null; }
file() { sed 's/ none$//' "$DOHA_BAT_FILE" 2> /dev/null; } # without "no learned capacity"
expect() { # name, got, want
    [ "$2" = "$3" ] && ok || bad "$1: got '$2', want '$3'"
}
save() { # cc rtc boot -> run save
    reset; [ -n "$1" ] && fake "$1"; [ -n "$2" ] && echo "$2" > "$T/rtc"
    [ -n "$3" ] && echo "$3" > "$T/boot_id"; run save
}
restore() { # file-content rtc bootid -> run restore, leaves cc_saved written
    reset; mkdir -p "$T/data"; [ -n "$1" ] && echo "$1" > "$DOHA_BAT_FILE"
    [ -n "$2" ] && echo "$2" > "$T/rtc"; [ -n "$3" ] && echo "$3" > "$T/boot_id"
    : > "$T/cc_saved"; run restore
}
got() { cat "$T/cc_saved"; }

# --- save
save 3000000 1000 bootA; expect "save normal" "$(file)" "3000000 1000 bootA"
save none 1000 bootA; expect "save none removes file" "$(file)" ""
mkdir -p "$T/data"; echo "1 2 x" > "$DOHA_BAT_FILE"; fake none; echo 5 > "$T/rtc"
echo x > "$T/boot_id"; run save
expect "save none removes this boot's file" "$(file)" ""
save 100000 1000 bootA; expect "save low SOC kept (driver judges)" "$(file)" "100000 1000 bootA"
save 0 1000 bootA; expect "save 0 uAh" "$(file)" "0 1000 bootA"
save 4000000 1000 bootA; expect "save full charge" "$(file)" "4000000 1000 bootA"
save -5 1000 bootA; expect "save negative (counter wrap) not saved" "$(file)" ""
save 99999999999999999999 1000 bootA
expect "save huge number passes through, driver refuses" "$(file)" "99999999999999999999 1000 bootA"
save 3000000 "" bootA; expect "save: RTC node missing" "$(file)" ""
reset; echo 1000 > "$T/rtc"; run save; expect "save: cc_saved node missing" "$(file)" ""
save 3000000 1000 ""; expect "save: boot id unreadable" "$(file)" "3000000 1000 unknown"
save "3000000 junk" 1000 bootA; expect "save junk (not a number)" "$(file)" ""
reset; mkdir -p "$T/data"; fake 3000000; echo 1000 > "$T/rtc"; echo b > "$T/boot_id"
run save; ls "$T/data" | grep -q tmp && bad "save leaves tmp file" || ok

# --- save: a level still pending (count not started yet) or not used
# file-content cc rtc bootid -> run save with a saved file already there
keep() {
    reset; mkdir -p "$T/data"; echo "$1" > "$DOHA_BAT_FILE"
    [ -n "$2" ] && fake "$2"; echo "$3" > "$T/rtc"; echo "$4" > "$T/boot_id"
    run save
}
save "pending 3000000 100" 1000 bootB
expect "save pending: real age kept" "$(file)" "3000000 900 bootB"
save "pending 3000000 0" 1000 bootB
expect "save pending age 0" "$(file)" "3000000 1000 bootB"
save "pending 3000000 1800" 5000 bootB
expect "save pending age 1800 kept" "$(file)" "3000000 3200 bootB"
save "pending 3000000 1801" 5000 bootB
expect "save pending stale age dropped" "$(file)" ""
save "pending 3000000 99999999999999999999" 5000 bootB
expect "save pending huge age dropped" "$(file)" ""
save "pending 3000000 500" 400 bootB
expect "save pending older than the RTC dropped" "$(file)" ""
save "pending 3000000" 1000 bootB; expect "save pending no age" "$(file)" ""
save "pending x 5" 1000 bootB; expect "save pending junk uAh" "$(file)" ""
save "pending 3000000 5 7" 1000 bootB; expect "save pending extra field" "$(file)" ""
save "pending 3000000 100" "" bootB; expect "save pending, RTC missing" "$(file)" ""
keep "3000000 1000 bootA" "pending 2000000 100" 1500 bootB
expect "save pending replaces an unused file" "$(file)" "2000000 1400 bootB"
keep "3000000 1000 bootA" none 1100 bootB
expect "save none keeps a file restore never used" "$(file)" "3000000 1000 bootA"
keep "3000000 1000" none 1100 bootB
expect "save none keeps an old-format file" "$(file)" "3000000 1000"
keep "3000000 1000 bootA" "" 1100 bootB
expect "save, cc_saved unreadable, keeps an unused file" "$(file)" "3000000 1000 bootA"
keep "3000000 1000 bootB" none 1100 bootB
expect "save none removes a file saved by this boot" "$(file)" ""
# a chain of restarts before the count starts: the age keeps growing
save "pending 3000000 1000" 2000 bootB; restore "$(file)" 2300 bootC
expect "pending saved, then restored with its full age" "$(got)" "3000000 1300"
save "pending 3000000 1700" 2000 bootB; restore "$(file)" 2101 bootC
expect "pending chain ends at 1800 s" "$(got)" ""

# --- restore
restore "3000000 1000 bootA" 1600 bootB
expect "restore fresh, other boot" "$(got)" "3000000 600"
[ -e "$DOHA_BAT_FILE" ] && bad "restore keeps file" || ok
restore "3000000 1000 bootA" 2800 bootB
expect "restore age exactly 1800 taken" "$(got)" "3000000 1800"
restore "3000000 1000 bootA" 2801 bootB
expect "restore age 1801 ignored" "$(got)" ""
[ -e "$DOHA_BAT_FILE" ] && bad "stale file kept" || ok
restore "3000000 1000 bootA" 1000 bootB
expect "restore age 0" "$(got)" "3000000 0"
restore "3000000 1000 bootA" 999 bootB; expect "RTC went backwards" "$(got)" ""
restore "3000000 1000 bootA" 1100 bootA; expect "same boot id" "$(got)" ""
restore "3000000 1000" 1100 bootB; expect "old format, no boot id" "$(got)" "3000000 100"
restore "garbage" 1100 bootB; expect "corrupt file text" "$(got)" ""
restore "3000000" 1100 bootB; expect "corrupt file one field" "$(got)" ""
restore "-3 1000 bootA" 1100 bootB; expect "corrupt file negative" "$(got)" ""
restore "99999999999999999999 1000 bootA" 1100 bootB; expect "level too long" "$(got)" ""
restore "3000000 99999999999999999999 bootA" 1100 bootB; expect "saved RTC too long" "$(got)" ""
restore "3000000 1000 bootA" 99999999999999999999 bootB; expect "RTC too long" "$(got)" ""
restore "3000000 1e3 bootA" 1100 bootB; expect "corrupt file non-digit RTC" "$(got)" ""
reset; mkdir -p "$T/data"; : > "$DOHA_BAT_FILE"; : > "$T/cc_saved"; echo 5 > "$T/rtc"
run restore; expect "empty file" "$(got)" ""
[ -e "$DOHA_BAT_FILE" ] && bad "corrupt file kept" || ok
restore "3000000 1000 bootA" "" bootB; expect "RTC node missing" "$(got)" ""
reset; mkdir -p "$T/data"; echo "3000000 1000 bootA" > "$DOHA_BAT_FILE"; echo 1100 > "$T/rtc"
echo bootB > "$T/boot_id"; DOHA_BAT_SYSFS=$T/nodir/cc_saved run restore
[ -e "$T/nodir" ] && bad "cc_saved node missing: created it" || ok
[ -e "$DOHA_BAT_FILE" ] && bad "file kept when node missing" || ok
reset; run restore; expect "no file: no write" "$(ls "$T")" ""
# write-once at the script level: the file is gone after one restore
restore "3000000 1000 bootA" 1100 bootB; : > "$T/cc_saved"; run restore
expect "second restore writes nothing" "$(got)" ""

# --- 32-bit boundary (#366/#256): Android's sh wraps at 2147483647, the host
# shell does not, so the refusals are asserted here and the script is checked
# for literals above int32.
save 3000000 2147483647 bootA; expect "save RTC 2147483647 accepted" "$(file)" "3000000 2147483647 bootA"
save 3000000 2147483648 bootA; expect "save RTC 2147483648 refused" "$(file)" ""
save 3000000 4294967295 bootA; expect "save RTC 4294967295 refused" "$(file)" ""
save 3000000 99999999999 bootA; expect "save RTC 11 digits refused" "$(file)" ""
save 3000000 999999999999 bootA; expect "save RTC 12 digits refused" "$(file)" ""
save "pending 3000000 100" 2147483648 bootB; expect "save pending, RTC 2147483648 refused" "$(file)" ""
save "pending 3000000 100" 99999999999 bootB; expect "save pending, RTC 11 digits refused" "$(file)" ""
save "pending 3000000 100" 2147483647 bootB; expect "save pending, RTC 2147483647 ok" "$(file)" "3000000 2147483547 bootB"
restore "3000000 2147483000 bootA" 2147483647 bootB; expect "restore both near int32 max (age 647 s)" "$(got)" "3000000 647"
restore "3000000 2147483647 bootA" 2147483647 bootB; expect "restore sr=r=2147483647" "$(got)" "3000000 0"
restore "3000000 1000 bootA" 2147483648 bootB; expect "restore RTC 2147483648 refused" "$(got)" ""
restore "3000000 1000 bootA" 4294967295 bootB; expect "restore RTC 4294967295 refused" "$(got)" ""
restore "3000000 1000 bootA" 99999999999 bootB; expect "restore RTC 11 digits refused" "$(got)" ""
restore "3000000 1000 bootA" 999999999999 bootB; expect "restore RTC 12 digits refused" "$(got)" ""
restore "3000000 2147483648 bootA" 2147483648 bootB; expect "restore sr=r=2147483648 refused" "$(got)" ""
restore "3000000 99999999999 bootA" 999999999999 bootB; expect "restore sr 11 digits refused" "$(got)" ""
restore "3000000 4294967296 bootA" 4294967297 bootB; expect "restore wrap-to-small pair refused" "$(got)" ""

# --- the learned full capacity (cc_full, file "full")
full() { cat "$T/data/full" 2> /dev/null; }
sfull() { # cc_full old-file -> run save with a level too
    reset; mkdir -p "$T/data"; fake 2000000; echo 1000 > "$T/rtc"; echo bootA > "$T/boot_id"
    [ -n "$1" ] && echo "$1" > "$T/cc_full"; [ -n "$2" ] && echo "$2" > "$T/data/full"
    run save
}
rfull() { # file level's-capacity -> run restore with a level too
    reset; mkdir -p "$T/data"; echo "$1" > "$T/data/full"; : > "$T/cc_full"; : > "$T/cc_saved"
    echo "2000000 1000 bootA${2:+ $2}" > "$DOHA_BAT_FILE"; echo 1060 > "$T/rtc"; echo bootB > "$T/boot_id"
    run restore
}
sfull "2400000 SB18C52858" ""; expect "full: saved" "$(full)" "2400000 SB18C52858"
expect "full: the level is saved with it" "$(file)" "2000000 1000 bootA 2400000"
sfull "2400000 SB18C52858" "2600000 SB18C52858"; expect "full: replaced" "$(full)" "2400000 SB18C52858"
sfull forgotten "2600000 SB18C52858"; expect "full: forgotten removes it" "$(full)" ""
sfull none "2600000 SB18C52858"
expect "full: none (never restored, refused, no id this boot) keeps it" "$(full)" "2600000 SB18C52858"
expect "full: and the level is saved as one of the design capacity" \
    "$(cat "$DOHA_BAT_FILE")" "2000000 1000 bootA none"
sfull "" "2600000 none"; expect "full: unreadable keeps it" "$(full)" "2600000 none"
sfull "junk x" "2600000 none"; expect "full: junk keeps it" "$(full)" "2600000 none"
sfull "2400000 a b" "2600000 none"; expect "full: extra field keeps it" "$(full)" "2600000 none"
ls "$T/data" | grep -q tmp && bad "full: tmp file left" || ok
rfull "2400000 SB18C52858" 2400000; expect "full: given to the driver" "$(cat "$T/cc_full")" "2400000 SB18C52858"
expect "full: the level too" "$(got)" "2000000 60"
expect "full: the file stays" "$(full)" "2400000 SB18C52858"
rfull "2400000" 2400000; expect "full: no id, not used" "$(cat "$T/cc_full")" ""
expect "full: a level counted against it is not used either" "$(got)" ""
rfull "2400000" none; expect "full: a level of the design capacity is" "$(got)" "2000000 60"
rfull "2400000 SB18C52858" 2600000; expect "full: level of another capacity not used" "$(got)" ""
rfull "2400000 SB18C52858"; expect "full: old level file, capacity learned: not used" "$(got)" ""
# the driver refuses the capacity (another battery id): cc_full stays "none"
reset; mkdir -p "$T/data"; echo "2400000 SB18C52857" > "$T/data/full"; echo none > "$T/cc_full"
chmod 444 "$T/cc_full"; : > "$T/cc_saved"; echo 1060 > "$T/rtc"; echo bootB > "$T/boot_id"
echo "2000000 1000 bootA 2400000" > "$DOHA_BAT_FILE"; run restore
if [ "$(id -u)" != 0 ]; then
    expect "full: refused, so the level is not used" "$(got)" ""
    expect "full: refused, the file stays" "$(full)" "2400000 SB18C52857"
fi
rfull "-5 none"; expect "full: negative not used" "$(cat "$T/cc_full")" ""

n=$(grep -oE '[0-9]{10,}' "$S" | awk '$1 > 2147483647' | wc -l)
expect "no literal above 2147483647 in the script" "$n" 0

echo "doha_battery.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
