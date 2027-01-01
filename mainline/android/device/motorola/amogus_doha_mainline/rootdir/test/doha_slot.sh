#!/system/bin/sh
# Make slot A the active slot from a mainline test boot on slot B
# (doha_android#252, docs/mainline/SLOT-SWITCH-252.md sections 3, 8.3; backlog
# 956). Usage:
#   doha_slot.sh --active              read-only: print a, b or unknown (from the
#                                      primary GPT's "active" bits of boot_a/boot_b)
#   doha_slot.sh a                     DRY RUN: says what it would do, exit 3
#   doha_slot.sh a --write-gpt         switch to A through the boot HAL (RISKY)
#   doha_slot.sh a --auto              like --write-gpt, but only when
#                                      /metadata/doha/slot_switch_enabled exists
#                                      (the owner's go-ahead marker), else exit 4
# Exit: 0 done or nothing to do (A already active), 1 refused (nothing
# written), 3 dry run, 4 --auto without the marker, 5 the write was tried and
# failed or did not pass the check: GPT state unknown, do NOT reboot into an
# OS (the caller stops in the bootloader), $DIR/slot_switch_failed is left so
# no later run writes again or overwrites the "pre" dumps (restore needs the
# owner).
#
# THE WRITE IS A PARTITION-TABLE CHANGE (CLAUDE.md: flag it): the qti boot HAL
# rewrites byte 6 of the A/B entries of both GPT copies, the type GUIDs and
# CRCs. The first real run needs the owner flagged first, from a RAM boot with
# slot A active (design phase 2 step 9). Refuses without --write-gpt/--auto.
# Never: "b" (set_active b stays manual, slot-fallback.sh --go), markBootSuccessful
# (the link below exists only around the one set-active call), any write to misc
# (AOSP's virtual A/B area at 32 KiB), a direct byte write: only bootctl writes.
# Guards: ro.boot.slot_suffix=_b; test build (ro.vendor.doha.adbkey_build=1);
# both GPT headers sane (signature, 128-byte entries, entry count from header
# bytes 80-87, entries where the dumps expect them) and both entry arrays
# equal; the GPT says B is active (a RAM boot with A active has nothing to
# switch, and set-active on an already active A would clear A's "successful"
# bit). Dumps before and after (kept in $DIR) are compared entry by entry
# against what hardware/qcom-caf/bootctrl boot_control.cpp
# boot_ctl_set_active_slot_for_partitions does for slot 0 (read in the 24.0
# tree): for each _a/_b pair whose name is in AB_PTN_LIST (gpt-utils.h:169)
# A gets the type GUID of the entry that was active (B's: a swap) and byte 6
# = 0x3F (AB_SLOT_ACTIVE_VAL, UPDATE_SLOT), B gets the other GUID (A's old
# one) and its old byte 6 with only the active bit 0x04 cleared, every other
# byte of both entries unchanged; pairs outside the list and all other
# entries unchanged; outside the entries only the header CRCs (bytes 16-19,
# 88-91) may differ. Both copies' post entry arrays equal, A the only active
# slot. Anything else: exit 5.
# Overrides DOHA_SLOT_* are for tests/doha-slot-selftest.sh only.
DEV=${DOHA_SLOT_DEV:-/dev/block/mmcblk0}
SECT=${DOHA_SLOT_SECTORS:-/sys/block/mmcblk0/size}
DIR=${DOHA_SLOT_DIR:-/metadata/doha}
TMPD=${DOHA_SLOT_TMP:-/dev/doha_slot}
KMSG=${DOHA_SLOT_KMSG:-/dev/kmsg}
BOOTCTL=${DOHA_SLOT_BOOTCTL:-bootctl}
LINK=${DOHA_SLOT_LINK:-/dev/block/bootdevice}
LINKTO=${DOHA_SLOT_LINKTO:-/dev/block/platform/soc@0/4744000.mmc}
ENABLE=${DOHA_SLOT_ENABLE:-$DIR/slot_switch_enabled}
BCT=${DOHA_SLOT_BCT:-30}
FAILED=$DIR/slot_switch_failed
msg() { echo "doha_slot: $*" > "$KMSG" 2> /dev/null; log -t doha_slot "$*" 2> /dev/null; echo "doha_slot: $*" >&2; }
# AB_PTN_LIST of hardware/qcom-caf/bootctrl/gpt-utils/gpt-utils.h (PTN_SWAP_LIST
# plus boot system vendor odm modem bluetooth): the pairs set-active touches.
ABLIST="xbl xbl_config multiimgoem multiimgqti tme_fw tme_seq_patch tme_cfg xbl_ac_config sbl1 rpm tz aboot abl hyp lksecapp keymaster cmnlib cmnlib32 cmnlib64 pmic apdp devcfg hosd keystore msadp mdtp mdtpsecapp dsp aop qupfw vbmeta dtbo imagefv ImageFv vm-bootsys shrm cpucp uefi aop_config uefisecapp featenabler vendor_boot recovery qweslicstore xbl_ramdump init_boot cpucp_dtb pvmfw spuservice soccp_debug soccp_dcd pdp pdp_cdb dcp secretkeeper soccp tz_ac_config tz_qti_config hyp_ac_config ipafw fsg vbmeta_system prov spss storsec logo mdm1m9kefs3 nvdef oem storesec systeminfo hidden cda dto aes laf splash bootlocker boot system vendor odm modem bluetooth"
# awk helpers on "od" lines of 128-byte entries (256 hex digits). nm(): the
# UTF-16LE name (entry bytes 56-127) up to its NUL; a name without NUL or with
# a non-ASCII unit gives "" (never matches a slot name).
AWKLIB='function hv(s) { return (index("0123456789abcdef", substr(s, 1, 1)) - 1) * 16 + index("0123456789abcdef", substr(s, 2, 1)) - 1 }
function nm(h,   s, k, u, c) { s = ""
  for (k = 113; k <= 253; k += 4) { u = substr(h, k, 4); if (u == "0000") return s
    if (substr(u, 3, 2) != "00") return ""; c = hv(substr(u, 1, 2)); if (c < 33 || c > 126) return ""
    s = s sprintf("%c", c) }
  return "" }
function act(h) { return int(hv(substr(h, 109, 2)) / 4) % 2 }'

# ents FILE OFFSET COUNT: one line of 256 hex digits per entry
ents() { od -An -v -tx1 -w128 -j "$2" -N $(( $3 * 128 )) "$1" 2> /dev/null | tr -d ' '; }
# bytes FILE OFFSET N: N bytes as hex digits
bytes() { od -An -v -tx1 -j "$2" -N "$3" "$1" 2> /dev/null | tr -d ' \n'; }
# le32 HEX8: little-endian 32-bit value (caller keeps it below 2^31)
le32() { echo $(( 0x$(echo "$1" | cut -c7-8)$(echo "$1" | cut -c5-6)$(echo "$1" | cut -c3-4)$(echo "$1" | cut -c1-2) )); }
# hdr FILE OFFSET ENTRY_LBA: CNT = entry count (1-128) if the header at
# OFFSET has the signature, 128-byte entries (bytes 84-87), entries at
# ENTRY_LBA (bytes 72-79, where the dumps expect them) and a count (bytes
# 80-83) the 32 dumped sectors hold
hdr() {
    CNT=
    h=$(bytes "$1" "$2" 92)
    [ ${#h} = 184 ] || return 1
    [ "$(echo "$h" | cut -c1-16)" = 4546492050415254 ] || return 1
    [ "$(echo "$h" | cut -c169-176)" = 80000000 ] || return 1
    l=$(echo "$h" | cut -c145-160)
    case "$l" in ??????[0-7]?00000000) ;; *) return 1;; esac
    [ "$(le32 "$(echo "$l" | cut -c1-8)")" = "$3" ] || return 1
    c=$(echo "$h" | cut -c161-168)
    case "$c" in ??000000) ;; *) return 1;; esac
    c=$(le32 "$c")
    [ "$c" -ge 1 ] && [ "$c" -le 128 ] || return 1
    CNT=$c
}
# dump DIRECTORY TAG: primary (LBA 0-33) and backup (last 33 sectors), and
# check both headers; sets NSECT, CNT (primary count) and CNTB
dump() {
    n=$(cat "$SECT" 2> /dev/null)
    case "$n" in ''|*[!0-9]*|??????????*) return 1;; esac
    [ "$n" -gt 100 ] || return 1
    NSECT=$n
    dd if="$DEV" of="$1/gpt-$2-primary.bin" bs=512 skip=0 count=34 2> /dev/null || return 1
    dd if="$DEV" of="$1/gpt-$2-backup.bin" bs=512 skip=$((n - 33)) count=33 2> /dev/null || return 1
    [ "$(wc -c < "$1/gpt-$2-primary.bin")" = 17408 ] &&
        [ "$(wc -c < "$1/gpt-$2-backup.bin")" = 16896 ] || return 1
    hdr "$1/gpt-$2-backup.bin" 16384 $((n - 33)) || return 1
    CNTB=$CNT
    hdr "$1/gpt-$2-primary.bin" 512 2 || return 1
    [ "$CNT" = "$CNTB" ]
}
# active_of FILE OFFSET: a, b or unknown, from the CNT entries at OFFSET
# (exactly one boot_a and one boot_b, exactly one of them active)
active_of() {
    ents "$1" "$2" "$CNT" | awk "$AWKLIB"'
    { n = nm($0); if (n == "boot_a") { na++; a = act($0) } else if (n == "boot_b") { nb++; b = act($0) } }
    END { if (na == 1 && nb == 1 && a == 1 && b == 0) print "a"
          else if (na == 1 && nb == 1 && b == 1 && a == 0) print "b"
          else print "unknown" }'
}
# pairs_ok PRE POST OFFSET: the entry-by-entry check of the header comment;
# prints the first problem and returns 1
pairs_ok() {
    { ents "$1" "$3" "$CNT" | sed 's/^/P /'; ents "$2" "$3" "$CNT" | sed 's/^/Q /'; } |
    awk -v list="$ABLIST" "$AWKLIB"'
    function bad(s) { if (!err) print s; err = 1 }
    BEGIN { k = split(list, L, " "); for (i = 1; i <= k; i++) inl[L[i]] = 1 }
    $1 == "P" { pre[++np] = $2; next }
    $1 == "Q" { post[++nq] = $2; next }
    END {
      if (np != nq || np == 0) bad("entry count " np " before, " nq " after")
      for (i = 1; i <= np; i++) {
        n = nm(pre[i]); if (n == "") continue
        s = substr(n, length(n) - 1); p = substr(n, 1, length(n) - 2)
        if (p == "") continue
        if (s == "_a") { if (p in A) bad("two entries named " n); A[p] = i }
        if (s == "_b") { if (p in B) bad("two entries named " n); B[p] = i }
      }
      for (p in A) if (p in B) {
        a = A[p]; b = B[p]; pa = pre[a]; pb = pre[b]; paired[a] = 1; paired[b] = 1
        if (!(p in inl)) { if (post[a] != pa || post[b] != pb) bad(p "_a/_b (not in the HAL list) changed"); continue }
        if (act(pa)) { ag = substr(pa, 1, 32); ig = substr(pb, 1, 32) }
        else if (act(pb)) { ag = substr(pb, 1, 32); ig = substr(pa, 1, 32) }
        else { bad(p ": neither slot was active before"); continue }
        vb = hv(substr(pb, 109, 2)); if (act(pb)) vb -= 4
        ea = ag substr(pa, 33, 76) "3f" substr(pa, 111)
        eb = ig substr(pb, 33, 76) sprintf("%02x", vb) substr(pb, 111)
        if (post[a] != ea) bad(p "_a is not (GUID of the old active entry, byte 6 = 0x3f, rest unchanged)")
        if (post[b] != eb) bad(p "_b is not (GUID of the old A entry, byte 6 = old & ~0x04, rest unchanged)")
      }
      for (i = 1; i <= np; i++) if (!(i in paired) && post[i] != pre[i]) bad("entry " i " (not an A/B pair) changed")
      exit err
    }'
}
# allowed ENTRIES_OFFSET HEADER_OFFSET: stdin = "cmp -l" lines; 1 if a
# differing byte lies outside the entries array (checked by pairs_ok) and
# the header's CRCs (16-19, 88-91)
allowed() {
    bad=0
    while read -r o x y; do
        o=$((o - 1))
        if [ $o -ge $1 ] && [ $o -lt $(( $1 + CNT * 128 )) ]; then :
        elif [ $o -ge $2 ] && [ $o -lt $(( $2 + 512 )) ]; then
            r=$(( o - $2 )); { [ $r -ge 16 ] && [ $r -lt 20 ]; } || { [ $r -ge 88 ] && [ $r -lt 92 ]; } || bad=1
        else bad=1; fi
    done
    return $bad
}
# failed WHY: exit 5, leave the marker
failed() {
    echo "$1" > "$FAILED" 2> /dev/null
    msg "$1: do NOT reboot into an OS, GPT state unknown, dumps in $DIR"
    exit 5
}

case "$1" in
--active)
    mkdir -p "$TMPD" 2> /dev/null
    r=unknown
    dump "$TMPD" act && r=$(active_of "$TMPD/gpt-act-primary.bin" 1024)
    rm -f "$TMPD/gpt-act-primary.bin" "$TMPD/gpt-act-backup.bin"
    echo "${r:-unknown}"
    exit 0;;
a) ;;
b) msg "refusing 'b': making B active is manual only (slot-fallback.sh --go), never from here"; exit 1;;
*) echo "usage: doha_slot.sh --active | a [--write-gpt|--auto]" >&2; exit 1;;
esac
MODE=dry
case "$2" in
'') ;;
--write-gpt) MODE=write;;
--auto) if [ -e "$ENABLE" ]; then MODE=write; else msg "--auto: no $ENABLE (owner's go-ahead marker): not switching"; exit 4; fi;;
*) msg "unknown argument '$2'"; exit 1;;
esac
if [ "$MODE" = dry ]; then
    msg "dry run: would dump the GPT, call '$BOOTCTL set-active-boot-slot 0' with $LINK -> $LINKTO, dump again and compare. Nothing written. Add --write-gpt (partition-table write: owner flagged first)."
    exit 3
fi
[ "$(getprop ro.boot.slot_suffix)" = _b ] || { msg "not on slot _b, refusing"; exit 1; }
[ "$(getprop ro.vendor.doha.adbkey_build)" = 1 ] || { msg "not a test build, refusing"; exit 1; }
[ ! -e "$FAILED" ] || { msg "an earlier switch failed its check ($FAILED): refusing, the dumps in $DIR are kept for the owner"; exit 1; }
command -v timeout > /dev/null 2>&1 || { msg "no timeout command: refusing (bootctl must be bounded)"; exit 1; }
mkdir -p "$DIR" 2> /dev/null
dump "$DIR" pre || { msg "can't dump the GPT or its headers are not as expected, refusing"; exit 1; }
cur=$(active_of "$DIR/gpt-pre-primary.bin" 1024)
if [ "$cur" = a ]; then msg "GPT already has A active (RAM boot?): nothing to switch, nothing written"; exit 0; fi
[ "$cur" = b ] || { msg "GPT active slot is '$cur', not b: refusing to write"; exit 1; }
[ "$(ents "$DIR/gpt-pre-primary.bin" 1024 "$CNT")" = "$(ents "$DIR/gpt-pre-backup.bin" 0 "$CNT")" ] ||
    { msg "the two GPT copies' entries differ before any write: refusing"; exit 1; }
{ [ ! -e "$LINK" ] && [ ! -L "$LINK" ]; } || { msg "$LINK exists already (init.doha.rc's link until the boot completes, #252): refusing, try again once sys.boot_completed=1"; exit 1; }
ln -s "$LINKTO" "$LINK" || { msg "can't make $LINK"; exit 1; }
# from here the link is ours: remove it on every way out (also when a caller's
# timeout kills this shell)
trap 'rm -f "$LINK"' EXIT
trap 'rm -f "$LINK"; exit 5' INT TERM HUP
msg "WRITE: $BOOTCTL set-active-boot-slot 0 (GPT slot bits, both copies)"
timeout -k 5 "$BCT" "$BOOTCTL" set-active-boot-slot 0; rc=$?
rm -f "$LINK"
[ $rc = 0 ] || failed "bootctl failed or timed out ($rc)"
dump "$DIR" post || failed "can't dump after the write, or a header is no longer as expected"
for c in primary:1024:512 backup:0:16384; do
    f=${c%%:*}; r=${c#*:}; eo=${r%%:*}; ho=${r#*:}
    cmp -l "$DIR/gpt-pre-$f.bin" "$DIR/gpt-post-$f.bin" 2> /dev/null | allowed $eo $ho
    [ $? = 0 ] || failed "$f GPT copy changed outside the entries and the header CRCs (dumps $DIR/gpt-{pre,post}-$f.bin)"
    why=$(pairs_ok "$DIR/gpt-pre-$f.bin" "$DIR/gpt-post-$f.bin" $eo) || failed "$f GPT copy: ${why:-entry check failed}"
done
[ "$(ents "$DIR/gpt-post-primary.bin" 1024 "$CNT")" = "$(ents "$DIR/gpt-post-backup.bin" 0 "$CNT")" ] ||
    failed "the two GPT copies' entries differ after the write"
[ "$(active_of "$DIR/gpt-post-primary.bin" 1024)" = a ] ||
    failed "after the write the GPT does not show A as the only active slot"
msg "slot A is now active (checked entry by entry in both GPT copies); the caller may reboot"
exit 0
