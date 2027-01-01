#!/vendor/bin/sh
# Which fingerprint sensor does this doha have: FPC or Egis? (doha_android
# #130, docs/clean-room/fingerprint-mainline.md "Variant ident"). The
# boot loader doesn't pass it, so read the factory record: Motorola's `hw`
# partition holds a chain of "utags" (what stock's /proc/hw/fps_id shows).
# Run once by init.doha.rc at "on init", which waits for it: hence few
# processes (one `od` per 4 KiB; one per tag took 2 s in a boot). Reports in
# vendor.doha.fps_id: fpc, egis or none; init then sets ro.vendor.hw.fps_id,
# the name stock uses.
#
# READ ONLY: the partition is only ever opened by `od`, for reading. (The
# downstream utags driver rewrites a chain it can't parse; this must not.)
#
# Format (utags.c): each tag is a 32-byte NUL-padded name, three big-endian
# 32-bit words (payload size, flags, util), then the payload padded to 4
# bytes. The chain starts with __UTAG_HEAD__ and ends with __UTAG_TAIL__.
# `fps_id/.range` etc. are other tags: only the exact names fps_id and
# fps_id2 count. The bytes are the positional parameters, as hex, so no shell
# string ever holds a NUL.
#
# Anything but exactly fpc or egis (+ one optional NUL) gives "none" and a
# log line with the raw hex: an unreadable or unparsed partition, a missing
# tag, a garbled chain, another value. Never a default vendor (LineageOS
# 23.2 defaulted to Egis and broke FPC units, Forgejo #3).
# fps_id2 holds the same value on the test unit; a difference is logged.
#
# 32-BIT ARITHMETIC (mksh): a size is checked as a 8-digit hex string whose
# first digit is 0-7, then against LIMIT, before it reaches $(( )).
# DOHA_HW_DEV / DOHA_FPS_LOG: host selftest overrides; unset they are the
# partition and /dev/kmsg.
DEV=${DOHA_HW_DEV:-/dev/block/by-name/hw}
LOG=${DOHA_FPS_LOG:-/dev/kmsg}
LIMIT=65536     # the chain is about 4 KiB; neither it nor a payload goes past this
WINDOW=4096     # bytes per read

log() { { echo "doha_fps_id: $*" >> "$LOG"; } 2> /dev/null; return 0; }
report() { setprop vendor.doha.fps_id "$1"; log "fps_id=$1 ($2)"; exit 0; }

# a 32-byte NUL-padded name as 64 hex digits
pad() { s=$1; while [ ${#s} -lt 64 ]; do s=${s}0; done; echo "$s"; }
N_HEAD=$(pad 5f5f555441475f484541445f5f)
N_TAIL=$(pad 5f5f555441475f5441494c5f5f)
N_ID=$(pad 6670735f6964)
N_ID2=$(pad 6670735f696432)

# val HEX: fpc, egis, or "" if not exactly one of them
val() {
    case "$1" in
    667063|66706300) echo fpc ;;
    65676973|6567697300) echo egis ;;
    esac
}

p=0 raw1= raw2= first=1 n=0
set --          # the bytes from offset p on that have been read
while [ $p -lt $LIMIT ] && [ $n -lt 2000 ]; do
    # a header and the longest payload that matters
    [ $# -ge 60 ] || set -- $(od -An -v -tx1 -j $p -N $WINDOW "$DEV" 2> /dev/null)
    [ $# -ge 44 ] || report none "short read at offset $p, or unreadable $DEV"
    nm=; i=0
    while [ $i -lt 32 ]; do nm=$nm$1; shift; i=$((i+1)); done
    sz=$1$2$3$4
    shift 12
    if [ $first = 1 ]; then
        [ "$nm" = "$N_HEAD" ] || report none "no __UTAG_HEAD__ at the start"
        first=0
    fi
    [ "$nm" != "$N_TAIL" ] || break
    case "$sz" in
    [0-7]???????) ;;
    *) report none "bad size $sz at offset $p" ;;
    esac
    case "$sz" in *[!0-9a-f]*) report none "bad size $sz at offset $p" ;; esac
    s=$((0x$sz))
    [ $s -le $LIMIT ] || report none "size $s too large at offset $p"
    skip=$(((s + 3) / 4 * 4))
    if [ "$nm" = "$N_ID" ] || [ "$nm" = "$N_ID2" ]; then
        [ $s -gt 0 ] && [ $s -le 16 ] || report none "odd payload size $s at offset $p"
        [ $# -ge $s ] || report none "short payload at offset $p"
        pl=; i=0
        while [ $i -lt $s ]; do pl=$pl$1; shift; i=$((i+1)); done
        skip=$((skip - s))
        p=$((p + s))
        if [ "$nm" = "$N_ID" ]; then raw1=$pl; else raw2=$pl; fi
    fi
    if [ $# -ge $skip ]; then shift $skip; else set --; fi
    p=$((p + 44 + skip))
    n=$((n + 1))
done
[ "$nm" = "$N_TAIL" ] || report none "no __UTAG_TAIL__ within $LIMIT bytes"

[ -n "$raw1" ] || report none "no fps_id tag"
v=$(val "$raw1")
[ -n "$v" ] || report none "unknown fps_id, hex $raw1"
if [ -n "$raw2" ] && [ "$(val "$raw2")" != "$v" ]; then
    log "fps_id2 differs: hex $raw2"
fi
report "$v" "from the hw partition"
