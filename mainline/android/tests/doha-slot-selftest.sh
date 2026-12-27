#!/bin/bash
# Host selftest of rootdir/test/doha_slot.sh and doha_slot_count.sh
# (doha_android#252, backlog 956; docs/mainline/SLOT-SWITCH-252.md 8.6). The
# "disk" is a small file with a real-layout GPT (primary at LBA 1-33, backup
# in the last 33 sectors, 128 entries); bootctl, getprop, log, sleep are
# stubs on PATH, kmsg and /metadata are temp paths via DOHA_* overrides.
# Touches no phone, no host device, no misc. Run:
#   bash mainline/android/tests/doha-slot-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
R=$here/../device/motorola/amogus_doha_mainline/rootdir/test
SLOT=$R/doha_slot.sh COUNT=$R/doha_slot_count.sh
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
mkdir "$t/bin" "$t/meta" "$t/mnt"
REALSLEEP=$(command -v sleep)
echo "/dev/x /metadata ext4 rw 0 0" > "$t/mounts"
# disk: 512 sectors, primary GPT at LBA 1 (entries LBA 2), backup at the end
# (entries LBA 479, header LBA 511), 128 entries of 128 bytes. Pairs in
# bootctl's AB_PTN_LIST: boot, modem, dtbo (dtbo with A active, as a pair set
# by hand could be); persist_a/_b is not in the list; system_a and userdata
# have no pair. Every entry has its own type GUID.
# mk ACTIVE [VARIANT]: VARIANT nonul (a "boot_bx" entry with the active bit
# that a prefix match would take for boot_b), count64 / size256 / count0
# (header fields), diffcopy (backup entries differ), dup (two boot_a)
mk() {
python3 -I - "$t/disk" "$1" "${2:-}" <<'PY'
import sys,struct
f,act,var=sys.argv[1:4]
N=512
d=bytearray(N*512)
def ent(i,name,attr6):
    e=bytearray(128)
    e[0:16]=bytes([0x10+i]*16); e[16:32]=bytes([0xb0+i]*16)
    e[32:48]=struct.pack('<QQ',100+i*10,109+i*10)
    e[48:56]=bytes([0,0,0,0,0,0,attr6,0])
    e[56:56+2*len(name)]=name.encode('utf-16-le')
    return e
A=0x3f if act=='a' else 0x1b   # 0x1b: priority 3, not active, retry 6
B=0x3f if act=='b' else 0x1b
L=[("modem_a",A),("boot_a",A),("boot_b",B),("system_a",0),("userdata",0),
   ("modem_b",B),("dtbo_a",0x3f),("dtbo_b",0x1b),("persist_a",0x1b),("persist_b",0x3f)]
if var=='nonul': L.append(("boot_bx",0x3f if act=='a' else 0x1b))
if var=='dup': L.append(("boot_a",A))
ents=bytearray(16384)
for i,(n,x) in enumerate(L):
    ents[i*128:(i+1)*128]=ent(i,n,x)
cnt,size=128,128
if var=='count64': cnt=64
if var=='count0': cnt=0
if var=='size256': size=256
def hdr(my,alt,elba):
    h=bytearray(92)
    h[0:8]=b"EFI PART"; h[8:12]=bytes([0,0,1,0]); h[12:16]=struct.pack('<I',92)
    h[24:32]=struct.pack('<Q',my); h[32:40]=struct.pack('<Q',alt)
    h[72:80]=struct.pack('<Q',elba); h[80:84]=struct.pack('<I',cnt); h[84:88]=struct.pack('<I',size)
    return h
d[510:512]=b'\x55\xaa'
d[1024:1024+16384]=ents
d[512:512+92]=hdr(1,N-1,2)
bk=(N-33)*512
d[bk:bk+16384]=ents
if var=='diffcopy': d[bk+20]^=1
d[bk+16384:bk+16384+92]=hdr(N-1,1,N-33)
open(f,'wb').write(d)
PY
}
cat > "$t/bin/getprop" <<G
#!/bin/sh
cat "$t/prop/\$1" 2>/dev/null
G
mkdir "$t/prop"
setp() { printf '%s\n' "$2" > "$t/prop/$1"; }
cat > "$t/bin/log" <<G
#!/bin/sh
# every message (kmsg is overwritten per line, as /dev/kmsg takes one record)
echo "\$*" >> "$t/logall"
G
cat > "$t/bin/sleep" <<G
#!/bin/sh
echo "sleep \$1" >> "$t/sleeps"
G
# fake bootctl: what hardware/qcom-caf/bootctrl does for set-active-boot-slot 0
# (A: GUID of the active entry and byte 6 = 0x3f; B: GUID of the old A entry,
# byte 6 & ~4; only AB_PTN_LIST pairs, both copies, header CRCs), plus faults
# by BC_MODE: name mbr primaryonly noswap abyte bbyte nonlist skip count
cat > "$t/bin/bootctl" <<G
#!/bin/sh
echo "bootctl \$*" >> "$t/calls"
[ -e "$t/linkseen" ] || { [ -L "$t/link" ] && : > "$t/linkseen"; }
[ "\$BC_FAIL" = 1 ] && exit 1
[ "\$BC_HANG" = 1 ] && exec $(command -v sleep) 20
[ "\$1 \$2" = "set-active-boot-slot 0" ] || exit 2
python3 -I - "$t/disk" "\${BC_MODE:-good}" <<'PY'
import sys
f,mode=sys.argv[1:3]
d=bytearray(open(f,'rb').read()); N=len(d)//512
LIST={'boot','modem','dtbo','vbmeta','abl','tz'}
def names(base):
    r={}
    for i in range(128):
        o=base+i*128
        r[d[o+56:o+128].decode('utf-16-le').split('\0')[0]]=o
    return r
P=names(1024)
def patch(base):
    nm=names(base)
    for p in LIST:
        if p+'_a' not in nm or p+'_b' not in nm: continue
        if mode=='skip' and p=='modem': continue
        oa,ob=nm[p+'_a'],nm[p+'_b']; pa,pb=P[p+'_a'],P[p+'_b']
        if d[pa+54]&4: ag,ig=bytes(d[pa:pa+16]),bytes(d[pb:pb+16])
        else: ag,ig=bytes(d[pb:pb+16]),bytes(d[pa:pa+16])
        if mode=='noswap' and p=='boot': ag,ig=bytes(d[oa:oa+16]),bytes(d[ob:ob+16])
        d[oa:oa+16]=ag; d[oa+54]=0x3f
        d[ob:ob+16]=ig; d[ob+54]&=~4&0xff
        if mode=='abyte' and p=='boot': d[oa+54]=0x3b
        if mode=='bbyte' and p=='boot': d[ob+54]&=~0x40&0xff; d[ob+54]|=0x80
        if mode=='name' and p=='boot': d[ob+56]=ord('X')
    if mode=='nonlist': d[nm['persist_a']+54]^=4
bk=(N-33)*512
patch(1024)
patch(bk)  # after P was read: both copies take the primary's GUIDs
d[512+16]^=1; d[512+88]^=1           # header + entries CRC
d[bk+16384+16]^=1; d[bk+16384+88]^=1
if mode=='primaryonly': d[bk:bk+16384]=open(f,'rb').read()[bk:bk+16384]
if mode=='mbr': d[100]=7
if mode=='count': d[512+80]=64
open(f,'wb').write(d)
PY
G
cat > "$t/bin/slotstub" <<G
#!/bin/sh
echo "slot \$*" >> "$t/calls"
[ "\$1" = --active ] && { [ "\$SLOT_AHANG" = 1 ] && exec $REALSLEEP 30; cat "$t/active" 2>/dev/null || echo b; exit 0; }
[ "\$SLOT_HANG" = 1 ] && exec $REALSLEEP 30
exit \${SLOT_RC:-0}
G
cat > "$t/bin/setprop" <<G
#!/bin/sh
echo "setprop \$*" >> "$t/calls"
G
chmod +x "$t/bin/"*
export PATH="$t/bin:$PATH"
export DOHA_SLOT_DEV=$t/disk DOHA_SLOT_DIR=$t/meta DOHA_SLOT_KMSG=$t/kmsg DOHA_SLOT_BOOTCTL=bootctl \
  DOHA_SLOT_LINK=$t/link DOHA_SLOT_LINKTO=$t/mnt DOHA_SLOT_TMP=$t/tmpd
echo 512 > "$t/sectors"; export DOHA_SLOT_SECTORS=$t/sectors
setp ro.boot.slot_suffix _b; setp ro.vendor.doha.adbkey_build 1
S() { sh "$SLOT" "$@"; }
reset() { : > "$t/calls"; rm -rf "$t/meta"/* "$t/link" "$t/linkseen" "$t/tmpd"; }

mk b; reset
[ "$(S --active)" = b ] && ok "--active reads b" || bad "--active b"
[ -z "$(ls -A "$t/meta")" ] && [ -d "$t/tmpd" ] && [ -z "$(ls -A "$t/tmpd")" ] && ok "--active: dumps in the tmp dir (made by it), removed, nothing in /metadata" || bad "--active dump place"
mk a; [ "$(S --active)" = a ] && ok "--active reads a" || bad "--active a"
mk b nonul; [ "$(S --active)" = b ] && ok "name match needs the UTF-16 NUL: active 'boot_bx' is not boot_b" || bad "nonul"
mk a nonul; [ "$(S --active)" = a ] && ok "name match needs the UTF-16 NUL (A active)" || bad "nonul a"
mk b count64; [ "$(S --active)" = b ] && ok "entry count read from the header (64)" || bad "count64"
for v in size256 count0 dup; do mk b $v; [ "$(S --active)" = unknown ] && ok "header/entries '$v': unknown" || bad "$v"; done
mk b; reset
S a > /dev/null 2>&1; rc=$?
[ $rc = 3 ] && ! [ -s "$t/calls" ] && ok "a without flag: dry run, exit 3, no bootctl" || bad "dry run rc=$rc"
S b --write-gpt > /dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "'b' refused" || bad "b refused"
S a --auto > /dev/null 2>&1; rc=$?
[ $rc = 4 ] && ! grep -q bootctl "$t/calls" && ok "--auto without marker: exit 4, no write" || bad "auto no marker rc=$rc"
mk a; reset; S a --auto > /dev/null 2>&1; rc=$?
[ $rc = 4 ] && ! grep -q bootctl "$t/calls" && ok "--auto without marker, A active: exit 4 (callers ask --active first)" || bad "auto no marker A rc=$rc"
mk b; reset
setp ro.boot.slot_suffix _a; S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "refused on slot _a" || bad "slot a refused"
setp ro.boot.slot_suffix _b; setp ro.vendor.doha.adbkey_build 0; S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "refused on a non-test build" || bad "non-test refused"
setp ro.vendor.doha.adbkey_build 1
mk a; reset; S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && ! grep -q bootctl "$t/calls" && ok "A already active in the GPT (RAM boot): no bootctl, nothing written" || bad "A active rc=$rc"
mk a; reset; touch "$t/meta/slot_switch_enabled"; S a --auto >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && ! grep -q bootctl "$t/calls" && ok "marker + A active: exit 0, no bootctl" || bad "marker A rc=$rc"
mk b; reset; mkdir -p "$t/meta"; ln -s x "$t/link"; S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && [ -L "$t/link" ] && ok "pre-existing (dangling) bootdevice link: refused, left alone" || bad "link refused rc=$rc"
mk b diffcopy; reset; S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "GPT copies differ before the write: refused" || bad "diffcopy rc=$rc"
for v in size256 count0; do mk b $v; reset; S a --write-gpt >/dev/null 2>&1; rc=$?
  [ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "header '$v': refused" || bad "header $v rc=$rc"; done
mk b; reset; S a --write-gpt >/dev/null 2>&1; rc=$?
if [ $rc = 0 ] && grep -qx 'bootctl set-active-boot-slot 0' "$t/calls" && [ "$(grep -c bootctl "$t/calls")" = 1 ] \
   && [ -e "$t/linkseen" ] && [ ! -e "$t/link" ] && [ "$(S --active)" = a ]; then ok "switch: one bootctl call, link only during it, GPT shows A, entry check passes"; else bad "switch rc=$rc"; fi
mk b; reset; BC_FAIL=1 S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 5 ] && [ ! -e "$t/link" ] && grep -q 'do NOT reboot' "$t/kmsg" && [ -e "$t/meta/slot_switch_failed" ] && ok "bootctl failure: exit 5, link removed, 'do NOT reboot', marker" || bad "bootctl fail rc=$rc"
S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && [ "$(grep -c bootctl "$t/calls")" = 1 ] && ok "after a failed switch: next run refused, no bootctl" || bad "failed marker rc=$rc"
mk b; reset; s0=$(date +%s); BC_HANG=1 DOHA_SLOT_BCT=1 S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 5 ] && [ ! -e "$t/link" ] && [ $(( $(date +%s) - s0 )) -lt 10 ] && ok "bootctl hangs: timeout, exit 5, link removed" || bad "bootctl hang rc=$rc"
mk b; reset; BC_HANG=1 DOHA_SLOT_BCT=20 timeout 2 sh "$SLOT" a --write-gpt >/dev/null 2>&1
[ -e "$t/linkseen" ] && [ ! -e "$t/link" ] && ok "killed by a caller's timeout during bootctl: link removed" || bad "trap link"
for m in name mbr primaryonly noswap abyte bbyte nonlist skip count; do
  mk b; reset; BC_MODE=$m S a --write-gpt >/dev/null 2>&1; rc=$?
  grep "do NOT" "$t/kmsg" | tail -1 | cut -c1-150 >&2
  [ $rc = 5 ] && grep -q 'do NOT reboot' "$t/kmsg" && ok "post-write check catches '$m': exit 5" || bad "compare $m rc=$rc"
done
mk b; reset; touch "$t/meta/slot_switch_enabled"; S a --auto >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && [ "$(S --active)" = a ] && ok "--auto with marker switches" || bad "auto marker rc=$rc"
# unreadable GPT
mk b; reset; echo 0 > "$t/sectors"; [ "$(S --active)" = unknown ] && S a --write-gpt >/dev/null 2>&1; rc=$?
[ $rc = 1 ] && ! grep -q bootctl "$t/calls" && ok "unreadable GPT: unknown, refused" || bad "unreadable rc=$rc"
echo 512 > "$t/sectors"

# --- counter ---
export DOHA_COUNT_DIR=$t/meta DOHA_COUNT_KMSG=$t/kmsg DOHA_COUNT_SLOT=$t/bin/slotstub \
  DOHA_COUNT_MOUNTS=$t/mounts DOHA_COUNT_BATT=$t/batt DOHA_COUNT_HEALTHY_AFTER=120 \
  DOHA_COUNT_DEV=$t/disk DOHA_COUNT_SLOTOUT=$t/count.out
setp init.svc.vendor.boot-qti running
mkdir "$t/batt"; C() { sh "$COUNT"; }
creset() { reset; : > "$t/sleeps"; rm -f "$t/active"; }
creset; C; [ "$(cat $t/meta/slotb_starts)" = 1 ] && ! grep -q 'slot a\|setprop' "$t/calls" && ok "fresh start: 0 -> 1, no switch" || bad "fresh"
creset; touch "$t/meta/slot_switch_enabled"; for i in 1 2 3 4 5 6 7; do C; done
[ "$(cat $t/meta/slotb_starts)" = 7 ] && ! grep -q 'slot a\|setprop' "$t/calls" && ok "starts 1-7: no switch" || bad "1-7"
C
if [ ! -e "$t/meta/slotb_starts" ] && [ "$(grep -c 'slot a --auto' "$t/calls")" = 1 ] && [ "$(grep -cx 'setprop debug.doha.slot_giveup 1' "$t/calls")" = 1 ] \
   && [ "$(grep -n 'slot a --auto\|^setprop' "$t/calls" | head -1 | grep -c slot)" = 1 ]; then ok "start 8: one switch, counter cleared, then the give-up property (no doha_return from late-fs)"; else bad "start 8"; fi
creset; for i in 1 2 3 4 5 6 7 8; do C; done
! grep -q 'slot a\|setprop' "$t/calls" && [ "$(cat $t/meta/slotb_starts)" = 8 ] && grep -q 'would switch' "$t/kmsg" && ok "without marker: only logs 'would switch', no switch, no return" || bad "no marker"
creset; touch "$t/meta/slot_switch_enabled"; C
before=$(cat $t/meta/slotb_starts); : > "$t/sleeps"; C
[ "$(cat $t/meta/slotb_starts)" = $((before + 1)) ] && grep -q 'sleep 120' "$t/sleeps" && ! grep -q 'mark\|successful' "$t/calls" && ok "healthy window: only logs, counter not reset, no mark call" || bad "healthy"
for v in "abc" "" "-3" "99999" "007x"; do
  creset; touch "$t/meta/slot_switch_enabled"; printf '%s\n' "$v" > "$t/meta/slotb_starts"; C
  grep -q 'slot a --auto' "$t/calls" && ok "corrupt counter '$v': switch to A" || bad "corrupt '$v'"
done
creset; touch "$t/meta/slot_switch_enabled"; mkdir "$t/meta/slotb_starts.tmp"; C
grep -q 'slot a --auto' "$t/calls" && ok "unwritable counter: switch to A" || bad "unwritable"
creset; touch "$t/meta/slot_switch_enabled"; SLOT_RC=1 sh -c "sh $COUNT" ; rm -f "$t/meta/slotb_starts"; printf 8 > "$t/meta/slotb_starts"; : > "$t/calls"
SLOT_RC=1 C; ! grep -q '^setprop' "$t/calls" && [ -e "$t/meta/slotb_starts" ] && ok "switch fails: no give-up property, counter kept" || bad "switch fails"
creset; setp ro.boot.slot_suffix _a; C; [ ! -e "$t/meta/slotb_starts" ] && ! [ -s "$t/calls" ] && ok "slot _a: exits, writes nothing" || bad "slot a"
setp ro.boot.slot_suffix _b
creset; echo a > "$t/active"; C; [ ! -e "$t/meta/slotb_starts" ] && ! grep -q 'slot a\|setprop' "$t/calls" && ok "RAM boot (GPT has A active): not counted" || bad "ram boot"
creset; touch "$t/meta/slot_switch_enabled"; echo 10 > "$t/batt/capacity"; echo Discharging > "$t/batt/status"; C
grep -q 'slot a --auto' "$t/calls" && ok "battery 10 % discharging: switch to A" || bad "battery"
creset; touch "$t/meta/slot_switch_enabled"; echo Charging > "$t/batt/status"; C
! grep -q 'slot a' "$t/calls" && ok "battery 10 % charging: stays" || bad "battery charging"
rm -rf "$t/batt"/*
# second PR 916 review: rc 5 or a timed-out switch stops in the bootloader
# (doha_slot.sh's "do NOT reboot into an OS"); refusals only log
over() { creset; touch "$t/meta/slot_switch_enabled"; printf 7 > "$t/meta/slotb_starts"; }
over; SLOT_RC=5 C
[ "$(grep '^setprop' "$t/calls" | tr '\n' '|')" = "setprop sys.powerctl reboot,bootloader|" ] && [ "$(cat "$t/meta/slotb_starts")" = 8 ] &&
  ok "switch rc 5: reboot,bootloader only (no give-up property), counter kept" || bad "rc 5: $(cat "$t/calls")"
over; s0=$(date +%s); SLOT_HANG=1 DOHA_COUNT_T2=1 C
[ "$(grep '^setprop' "$t/calls" | tr '\n' '|')" = "setprop sys.powerctl reboot,bootloader|" ] && [ $(( $(date +%s) - s0 )) -lt 15 ] &&
  ok "switch hangs: killed by timeout, reboot,bootloader" || bad "switch hang: $(cat "$t/calls")"
for r in 1 3 4; do over; SLOT_RC=$r C
  ! grep -q '^setprop' "$t/calls" && grep -q "refused (rc $r" "$t/logall" && ok "switch rc $r: refused, no reboot, no give-up" || bad "rc $r"; done
# --active bounded: a hung query counts nothing and returns
creset; s0=$(date +%s); SLOT_AHANG=1 DOHA_COUNT_T1=1 C
[ ! -e "$t/meta/slotb_starts" ] && ! grep -q 'slot a' "$t/calls" && [ $(( $(date +%s) - s0 )) -lt 15 ] &&
  ok "--active hangs: killed by timeout, not counted" || bad "--active hang"
# the disk may appear late (coldboot): bounded wait, then the query decides
creset; : > "$t/logall"; DOHA_COUNT_DEV=$t/nodev C
[ "$(grep -cx 'sleep 1' "$t/sleeps")" = 20 ] && grep -q "$t/nodev missing after 20 s" "$t/logall" && ok "disk missing: waits 20 s, bounded" || bad "disk wait"
creset; C; ! grep -qx 'sleep 1' "$t/sleeps" && ok "disk present: no wait" || bad "disk present wait"
# the boot HAL must be running before bootctl is called (else nothing written)
over; setp init.svc.vendor.boot-qti ''; C
! grep -q 'slot a' "$t/calls" && ! grep -q '^setprop' "$t/calls" && [ "$(grep -cx 'sleep 1' "$t/sleeps")" = 20 ] &&
  grep -q 'boot HAL not running' "$t/logall" && ok "boot HAL not running: bounded wait, no switch, no reboot" || bad "HAL wait"
setp init.svc.vendor.boot-qti running

# --- the give-up return waits for a completed boot (doha-test.rc) ---
RC=$R/doha-test.rc
grep -q '^on property:debug.doha.slot_giveup=1 && property:sys.boot_completed=1$' "$RC" &&
  grep -A1 '^on property:debug.doha.slot_giveup=1' "$RC" | grep -q 'start doha_return_lease' &&
  grep -q '^service doha_return_lease /system/bin/sh /vendor/bin/doha_return.sh doha-slot-lease$' "$RC" &&
  ! grep -vE '^\s*#' "$COUNT" | grep -qE 'sh [^ ]*(RETURN|doha_return)' &&
  ok "give-up: doha_return_lease starts on slot_giveup + sys.boot_completed, the counter never runs doha_return" || bad "give-up trigger"
# started on late-fs (mmcblk0 after coldboot, boot HAL), never on early-init
grep -A1 '^on late-fs && property:ro.boot.slot_suffix=_b$' "$RC" | grep -q 'start doha_slot_count' &&
  [ "$(grep -B1 'start doha_slot_count' "$RC" | grep -c '^on early-init')" = 0 ] &&
  ok "doha_slot_count starts on late-fs with _b, not on early-init" || bad "counter trigger"
# doha_return's own slot cases: tests/doha-return-selftest.sh

# --- slot B marked at each boot (#252, 10.6): init.doha.rc's link, no count ---
for v in armed linked done; do
  creset; touch "$t/meta/slot_switch_enabled"; printf 8 > "$t/meta/slotb_starts"; setp vendor.doha.slotb_mark $v; : > "$t/kmsg"; C
  [ "$(cat $t/meta/slotb_starts)" = 8 ] && ! [ -s "$t/calls" ] && grep -q 'marked successful at each boot' "$t/kmsg" &&
    ok "vendor.doha.slotb_mark=$v: not counted, no switch" || bad "slotb_mark $v"
done
creset; setp vendor.doha.slotb_mark 300; C
[ "$(cat $t/meta/slotb_starts)" = 1 ] && ok "vendor.doha.slotb_mark=300 (timer image): counted as before" || bad "slotb_mark timer"
rm -f "$t/prop/vendor.doha.slotb_mark"
IRC=$R/../init.doha.rc
grep -A1 '^on early-init && property:ro.boot.slot_suffix=_b$' "$IRC" | grep -qx '    setprop vendor.doha.slotb_mark ${ro.boot.doha.timeout:-armed}' &&
  grep -A2 '^on post-fs-data && property:vendor.doha.slotb_mark=armed$' "$IRC" | grep -qx '    symlink /dev/block/platform/soc@0/4744000.mmc /dev/block/bootdevice' &&
  grep -A1 '^on property:sys.boot_completed=1 && property:vendor.doha.slotb_mark=linked$' "$IRC" | grep -qx '    rm /dev/block/bootdevice' &&
  [ "$(grep -c 'bootdevice' "$IRC" | tr -d ' ')" -ge 2 ] &&
  [ "$(grep -vE '^\s*#' "$IRC" | grep -c 'symlink .*/dev/block/bootdevice')" = 1 ] &&
  ok "init.doha.rc: link only on _b without timer, from post-fs-data, removed at boot completion" || bad "init.doha.rc slotb link"
[ "$(grep -vE '^\s*#' "$IRC" | grep -cE 'mark-boot-successful|set-active-boot-slot|bootctl')" = 0 ] &&
  ok "init.doha.rc calls no bootctl itself (vold's commit marks)" || bad "init.doha.rc bootctl call"

# --- static: nothing in the new scripts can do what the design forbids ---
bads=$(grep -vE '^\s*#' "$SLOT" "$COUNT" | grep -E 'markBootSuccessful|mark_boot_successful|mark-boot-successful|set-active-boot-slot 1|set_active b|of=[^ ]*(misc|mmcblk)|sgdisk|sfdisk|/misc' )
[ -z "$bads" ] && ok "no mark-successful, set-active 1/b, misc, GPT tool or dd to a device in the code" || { bad "forbidden pattern: $bads"; }
[ $fail = 0 ] && { echo "selftest passed"; exit 0; } || { echo "selftest FAILED"; exit 1; }
