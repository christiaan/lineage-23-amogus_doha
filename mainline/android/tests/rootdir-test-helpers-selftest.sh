#!/bin/bash
# Host selftest of rootdir/test/doha-adbwifi.sh and doha-usb-dmesg.sh
# (doha_android#87/#220/#254, backlog 512). SAFETY: /sys, /proc and
# /dev/kmsg are replaced by a fake tree (DOHA_SYS, DOHA_PROC, DOHA_KMSG,
# DOHA_PRINTK_DEVKMSG); iw, ip, dmesg and sleep are stubs first on PATH. The
# stub sleep advances the fake /proc/uptime by 1 s and ends adbwifi's
# endless loop by killing its parent shell after MAXSLEEP calls.
# Documents current behaviour. Run: bash mainline/android/tests/rootdir-test-helpers-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
dir=$(echo "$here"/../device/motorola/amogus_doha_mainline/rootdir/test)
wifi=$dir/doha-adbwifi.sh usb=$dir/doha-usb-dmesg.sh
. "$here/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat > "$t/bin/iw" <<'D'
#!/bin/sh
echo "$*" >> "$T/iw.log"
case "$*" in *"wowlan enable"*) [ -n "$FAKE_IW_FAIL" ] && exit 1;; esac
exit 0
D
cat > "$t/bin/ip" <<'D'
#!/bin/sh
echo "$*" >> "$T/ip.log"
case "$*" in *-6*) [ -s "$T/ip6.out" ] && sed 's/^/    inet6 /; s/$/ scope global/' "$T/ip6.out"; exit 0;; esac
[ -s "$T/ip.out" ] && echo "    inet $(cat "$T/ip.out")/24 brd 192.168.77.255 scope global wlan0"
exit 0
D
for fw in iptables ip6tables; do
cat > "$t/bin/$fw" <<'D'
#!/bin/sh
# fake netfilter: -C succeeds once -I INPUT was done, -D undoes it
n=${0##*/}; echo "$n $*" >> "$T/fw.log"
case "$*" in
*" -C INPUT"*) [ -e "$T/fw.$n" ];;
*" -I INPUT"*) : > "$T/fw.$n";;
*" -D INPUT"*) [ -e "$T/fw.$n" ] && rm "$T/fw.$n";;
*) exit 0;;
esac
D
done
cat > "$t/bin/sleep" <<'D'
#!/bin/sh
n=$(cat "$T/sleeps" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$T/sleeps"
cat "$T/kmsg" >> "$T/kmsg.acc" 2>/dev/null; : > "$T/kmsg"
read up rest < "$T/proc/uptime"; echo "$((${up%.*} + 1)).00 0.00" > "$T/proc/uptime"
[ -x "$T/hook" ] && . "$T/hook"
[ "$n" -ge "${MAXSLEEP:-2}" ] && kill $PPID
exit 0
D
cat > "$t/bin/dmesg" <<'D'
#!/bin/sh
echo "limit-during-dmesg=$(cat "$DOHA_PRINTK_DEVKMSG" 2>/dev/null)" > "$T/during"
cat "$T/dmesg.in"
D
chmod +x "$t/bin"/*
S=$t/sys P=$t/proc
ESTAB='   0: 054DA8C0:15B3 0200A8C0:D431 01 00000000:00000000 00:00000000 00000000     0        0 1 1 0 0'
LISTEN='   1: 00000000:15B3 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 2 1 0 0'
HDR='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
mk() { # fresh fake world, phy0 present, ip 192.168.77.5, no sockets
	rm -rf "$S" "$P" "$t"/fw.* "$t"/ip6.out "$t"/*.log "$t/sleeps" "$t/hook" "$t/kmsg" "$t/kmsg.acc" "$t/during"
	mkdir -p "$S/class/net/wlan0/phy80211" "$S/power" "$P/net"
	echo phy0 > "$S/class/net/wlan0/phy80211/name"; : > "$S/power/wake_lock"; : > "$S/power/wake_unlock"
	echo "100.00 0.00" > "$P/uptime"; echo 192.168.77.5 > "$t/ip.out"; : > "$t/kmsg"
	echo "$HDR" > "$P/net/tcp"; echo "$HDR" > "$P/net/tcp6"
}
cl() { ( T=$t PATH=$t/bin:$PATH DOHA_SYS=$S DOHA_PROC=$P DOHA_KMSG=$t/kmsg "$@"; exit $? ) > /dev/null 2>&1; }
enables() { cat "$t/iw.log" 2>/dev/null | grep -c 'wowlan enable'; }
# the stub sleep moves kmsg to kmsg.acc before each sleep, so the counts span the whole run
kmsg() { cat "$t/kmsg.acc" "$t/kmsg" 2>/dev/null | grep -c "$1"; }

echo "== doha-adbwifi.sh"
mk; cl env MAXSLEEP=2 sh "$wifi"
doha_expect arm_once "$(enables)" 1
doha_expect arm_disable_then_enable "$(sed -n '1p' "$t/iw.log")|$(sed -n '2p' "$t/iw.log" | cut -d' ' -f1-5)" "phy phy0 wowlan disable|phy phy0 wowlan enable disconnect"
want_arp="12+08:06:-:-:-:-:-:-:00:01:-:-:-:-:-:-:-:-:-:-:-:-:-:-:-:-:c0:a8:4d:05"
doha_expect arm_patterns "$(sed -n '2p' "$t/iw.log" | cut -d' ' -f6-)" "patterns 36+15:b3 $want_arp 12+88:8e"
doha_expect arp_pattern_is_30_bytes "$(echo "$want_arp" | cut -d+ -f2 | tr ':' '\n' | wc -l)" 30
doha_expect arm_logged "$(kmsg 'armed phy0 for 192.168.77.5')" 1
doha_expect start_releases_lock "$(cat "$S/power/wake_unlock")" adbwifi
doha_expect no_session_no_lock "$(wc -c < "$S/power/wake_lock")" 0
# the same address is not armed again
mk; cl env MAXSLEEP=5 sh "$wifi"; doha_expect arm_not_repeated "$(enables)" 1
# the address changes: armed again for the new one
mk; echo 'echo 10.0.0.77 > "$T/ip.out"' > "$t/hook"; chmod +x "$t/hook"; cl env MAXSLEEP=4 sh "$wifi"
doha_expect rearm_on_ip_change "$(enables)$(kmsg 'armed phy0 for 10.0.0.77')" 21
doha_expect rearm_new_ip_in_pattern "$(grep -c ':0a:00:00:4d ' "$t/iw.log")" 1
# no address: nothing armed
mk; : > "$t/ip.out"; cl env MAXSLEEP=3 sh "$wifi"; doha_expect no_ip_no_arm "$(enables)" 0
# no phy (wifi not up): nothing armed, no iw call
mk; rm "$S/class/net/wlan0/phy80211/name"; cl env MAXSLEEP=3 sh "$wifi"
doha_expect no_phy_no_iw "$([ -e "$t/iw.log" ] && echo iw || echo none)" none
# arming fails: retried every 10 s, not every second
mk; cl env FAKE_IW_FAIL=1 MAXSLEEP=12 sh "$wifi"
doha_expect arm_fail_retry_10s "$(enables)" 2
doha_expect arm_fail_logged "$(kmsg 'arming phy0 for 192.168.77.5 failed')" 2
# an established session on 5555 (IPv4 table) takes the wakelock
mk; echo "$ESTAB" >> "$P/net/tcp"; cl env MAXSLEEP=2 sh "$wifi"
doha_expect session_holds_lock "$(cat "$S/power/wake_lock")" adbwifi
doha_expect session_logged "$(kmsg 'session open, holding')" 1
# an adb session on another interface (rmnet, local address 10.1.2.3) or on lo does not
OTHER="${ESTAB/054DA8C0/0302010A}"; LO="${ESTAB/054DA8C0/0100007F}"
mk; echo "$OTHER" >> "$P/net/tcp"; echo "$LO" >> "$P/net/tcp"
cl env MAXSLEEP=3 sh "$wifi"; doha_expect other_iface_no_lock "$(wc -c < "$S/power/wake_lock")" 0
# IPv4-mapped (adbd's dual-stack socket) on wlan0's address counts, on another address does not
MAP="   0: 0000000000000000FFFF0000054DA8C0:15B3 0000000000000000FFFF0000024DA8C0:D431 01 0 0:0 0 0 0 1 1 0 0"
mk; echo "$MAP" >> "$P/net/tcp6"; cl env MAXSLEEP=2 sh "$wifi"; doha_expect mapped_v4_counts "$(cat "$S/power/wake_lock")" adbwifi
mk; echo "${MAP/054DA8C0:15B3/0302010A:15B3}" >> "$P/net/tcp6"; echo "${MAP/FFFF0000054DA8C0/FFFF0000010A0A0A}" >> "$P/net/tcp6"
cl env MAXSLEEP=3 sh "$wifi"; doha_expect mapped_other_addr_no_lock "$(wc -c < "$S/power/wake_lock")" 0
# native IPv6 on wlan0: 2001:db8::5 = 0x20010db8 00000000 00000000 05000000 little-endian words
echo "2001:db8::5/64" > "$t/ip6.out.src"
V6="   0: B80D0120000000000000000005000000:15B3 B80D0120000000000000000001000000:D431 01 0 0:0 0 0 0 1 1 0 0"
mk; cp "$t/ip6.out.src" "$t/ip6.out"; echo "$V6" >> "$P/net/tcp6"; cl env MAXSLEEP=2 sh "$wifi"
doha_expect v6_on_wlan0_counts "$(cat "$S/power/wake_lock")" adbwifi
# full-form and link-local with "::" at the start/middle: fe80::1 -> 000080FE 00000000 00000000 01000000
mk; echo "fe80:0:0:0:0:0:0:1/64" > "$t/ip6.out"; echo "   0: 000080FE000000000000000001000000:15B3 000080FE000000000000000002000000:D431 01 0 0:0 0 0 0 1 1 0 0" >> "$P/net/tcp6"
cl env MAXSLEEP=2 sh "$wifi"; doha_expect v6_full_form "$(cat "$S/power/wake_lock")" adbwifi
mk; cp "$t/ip6.out.src" "$t/ip6.out"; echo "${V6/05000000:15B3/06000000:15B3}" >> "$P/net/tcp6"; cl env MAXSLEEP=3 sh "$wifi"
doha_expect v6_other_addr_no_lock "$(wc -c < "$S/power/wake_lock")" 0
# wlan0 without any address: no session counts
mk; : > "$t/ip.out"; echo "$ESTAB" >> "$P/net/tcp"; cl env MAXSLEEP=3 sh "$wifi"; doha_expect no_addr_no_lock "$(wc -c < "$S/power/wake_lock")" 0
# firewall: port 5555 dropped except wlan0/lo, for v4 and v6, set up once, re-checked every 10 s
mk; cl env MAXSLEEP=2 sh "$wifi"
doha_expect fw_chain_v4 "$(grep '^iptables' "$t/fw.log" | cut -d' ' -f2- | tr '\n' ';')" "-w 5 -C INPUT -p tcp --dport 5555 -j doha_adb;-w 5 -N doha_adb;-w 5 -F doha_adb;-w 5 -A doha_adb -i lo -j RETURN;-w 5 -A doha_adb -i wlan0 -j RETURN;-w 5 -A doha_adb -j DROP;-w 5 -I INPUT 1 -p tcp --dport 5555 -j doha_adb;"
doha_expect fw_v6_too "$(grep -c '^ip6tables .*-A doha_adb -j DROP' "$t/fw.log")" 1
doha_expect fw_logged "$(kmsg 'port 5555 dropped except wlan0/lo')" 2
mk; cl env MAXSLEEP=25 sh "$wifi"
doha_expect fw_checked_every_10s_not_redone "$(grep -c '^iptables.* -C INPUT' "$t/fw.log")$(grep -c '^iptables.* -I INPUT' "$t/fw.log")" 31
# netd wipes the table: the rule is put back
mk; echo 'rm -f "$T/fw.iptables"' > "$t/hook"; chmod +x "$t/hook"; cl env MAXSLEEP=12 sh "$wifi"
doha_expect fw_restored_after_wipe "$(grep -c '^iptables.* -I INPUT' "$t/fw.log")" 2
# no iptables binary: logged, nothing else breaks
# (PATH without the stubs and without /usr/sbin, so the host's iptables is not found either)
mk; mkdir -p "$t/bin2"; for x in iw ip sleep; do ln -sf "$t/bin/$x" "$t/bin2/$x"; done
cl env PATH=$t/bin2:/usr/bin:/bin MAXSLEEP=2 sh "$wifi"; doha_expect fw_no_binary "$(kmsg 'no iptables, port 5555 not restricted')$(kmsg 'no ip6tables')$(enables)" 111
# a listening socket (state 0A) or another port does not
mk; echo "$LISTEN" >> "$P/net/tcp"; echo "${ESTAB/15B3/1F90}" >> "$P/net/tcp"; echo "${ESTAB/ 01 / 06 }" >> "$P/net/tcp"
cl env MAXSLEEP=3 sh "$wifi"; doha_expect no_lock_for_listen_other_port "$(wc -c < "$S/power/wake_lock")" 0
# released only IDLE s after the last session: session gone after the 1st sleep
mk; echo "$ESTAB" >> "$P/net/tcp"; echo 'echo "$HDR" > "$T/proc/net/tcp"' > "$t/hook"; chmod +x "$t/hook"
cl env HDR="$HDR" DOHA_ADBWIFI_IDLE=5 MAXSLEEP=5 sh "$wifi"
doha_expect idle_not_yet "$(kmsg 'released')" 0
mk; echo "$ESTAB" >> "$P/net/tcp"; echo 'echo "$HDR" > "$T/proc/net/tcp"' > "$t/hook"; chmod +x "$t/hook"
cl env HDR="$HDR" DOHA_ADBWIFI_IDLE=5 MAXSLEEP=7 sh "$wifi"
doha_expect idle_released "$(kmsg 'no session for 5 s, released')$(cat "$S/power/wake_unlock")" 1adbwifi
# a reconnect inside the idle time restarts it
mk; echo "$ESTAB" >> "$P/net/tcp"
cat > "$t/hook" <<'D'
case $n in 1) echo "$HDR" > "$T/proc/net/tcp";; 3) echo "$ESTAB" >> "$T/proc/net/tcp";; 4) echo "$HDR" > "$T/proc/net/tcp";; esac
D
chmod +x "$t/hook"; cl env HDR="$HDR" ESTAB="$ESTAB" DOHA_ADBWIFI_IDLE=3 MAXSLEEP=6 sh "$wifi"
doha_expect idle_restarts_on_reconnect "$(kmsg 'released')$(kmsg 'session open')" 01
# malformed IPv6 groups (#254/#256): a group of 5+ hex digits (9+ wraps in the
# phone's 32-bit mksh; dash is 64-bit and cannot show that, so check the output
# instead), a zone id and an empty group must skip that address only: the other
# address still counts, the script runs on, the firewall and the lock work
mkv6() { # lines of ip6.out; wlan0 session on 2001:db8::5
	mk; printf '%s\n' "$@" > "$t/ip6.out"; echo "$V6" >> "$P/net/tcp6"; echo "$ESTAB" >> "$P/net/tcp"
}
for bad in 2001:db8::123456789 2001:db8::12345 2001:db8::1%wlan0 1:2:3:4:5:6:7:8:9 2001:db8::zz 1:::5; do
	mkv6 "$bad/64"; : > "$t/ip.out"
	cl env MAXSLEEP=3 sh "$wifi"
	doha_expect "v6_bad_${bad//[^0-9a-z]/_}_no_lock" "$(wc -c < "$S/power/wake_lock")|$(grep -c '^iptables.* -I INPUT' "$t/fw.log")" "0|1"
done
mkv6 "2001:db8::123456789/64" "2001:db8::5/64"; : > "$t/ip.out"
cl env MAXSLEEP=2 sh "$wifi"; doha_expect v6_bad_then_good_counts "$(cat "$S/power/wake_lock")" adbwifi
# the helper itself: a bad group gives no output line, a good one a 32-digit word
mkv6 "2001:db8::123456789/64" "2001:db8::5/64" "::1/128"
out=$(PATH=$t/bin:$PATH T=$t sh -c "$(sed -n '/^ipv6hex()/,/^}/p' "$wifi"); ipv6hex")
doha_expect ipv6hex_skips_bad_group "$(echo "$out" | tr '\n' ' ')" "B80D0120000000000000000005000000 00000000000000000000000001000000 "
# DOHA_ADBWIFI_IDLE: text, empty, 6+ digits and 32-bit-overflow values fall back to 60
for iv in abc 1e9 -5 123456 3000000000 99999999999; do
	mk; cl env DOHA_ADBWIFI_IDLE=$iv MAXSLEEP=1 sh "$wifi"
	doha_expect "idle_bad_${iv}_defaults_60" "$(kmsg 'start (idle 60 s)')" 1
done
mk; cl env DOHA_ADBWIFI_IDLE=99999 MAXSLEEP=1 sh "$wifi"; doha_expect idle_99999_kept "$(kmsg 'start (idle 99999 s)')" 1
# bare and under nohup in the background, waited for
for pre in "" nohup; do
	mk; ( T=$t PATH=$t/bin:$PATH DOHA_SYS=$S DOHA_PROC=$P DOHA_KMSG=$t/kmsg MAXSLEEP=2 $pre sh "$wifi" > /dev/null 2>&1 ) 2> /dev/null &
	wait
	doha_expect "adbwifi_background_${pre:-bare}" "$(enables)" 1
done
# off: disarm and release; exit 0; no loop
mk; : > "$t/fw.iptables"; cl env MAXSLEEP=1 sh "$wifi" off; rc=$?
doha_expect off_removes_firewall "$(grep -c '^iptables.* -D INPUT -p tcp --dport 5555 -j doha_adb' "$t/fw.log")$(grep -c '^ip6tables.* -X doha_adb' "$t/fw.log")" 21
doha_expect off "$rc|$(paste -sd, "$t/iw.log")|$(cat "$S/power/wake_unlock")|$(kmsg 'off')|$(cat "$t/sleeps" 2>/dev/null)" "0|phy phy0 wowlan disable,phy phy0 wowlan enable disconnect magic-packet|adbwifi|1|"
mk; rm "$S/class/net/wlan0/phy80211/name"; cl sh "$wifi" off; rc=$?
doha_expect off_no_phy "$rc$([ -e "$t/iw.log" ] && echo iw)$(cat "$S/power/wake_unlock")" 0adbwifi
doha_expect adbwifi_defaults "$(grep -c 'DOHA_SYS:-/sys\|DOHA_PROC:-/proc\|DOHA_KMSG:-/dev/kmsg' "$wifi")" 7

echo "== doha-usb-dmesg.sh"
ul() { ( T=$t PATH=$t/bin:$PATH DOHA_PRINTK_DEVKMSG=$t/lim DOHA_KMSG=$t/kmsg "$@"; exit $? ) > /dev/null 2>&1; }
mkd() { rm -f "$t/during" "$t/lim"; : > "$t/kmsg"; echo "$1" > "$t/lim"; }
cat > "$t/dmesg.in" <<'D'
[    1.0] unrelated line
[    2.0] dwc3 a600000.usb: probe
[    3.0] UDC core: something
[    4.0] Gadget thing
[    5.0] audit: type=1400 avc: denied ffs gadget udc
[    6.0] avc:  denied { read } for ffs
[    7.0] configfs mounted
[    8.0] FunctionFS ready: functionfs
[    9.0] usb-ffs adb
[   10.0] android_usb ok
D
mkd ratelimit; ul sh "$usb"; rc=$?
doha_expect usb_rc "$rc" 0
doha_expect usb_filter "$(sed 's/^early-usb: \[ *\([0-9.]*\)\].*/\1/' "$t/kmsg" | tr '\n' '|')" "2.0|3.0|4.0|7.0|8.0|9.0|10.0|"
doha_expect usb_no_audit_avc "$(grep -c 'audit:\|avc:' "$t/kmsg")" 0
doha_expect usb_limit_lifted_during "$(cat "$t/during")" "limit-during-dmesg=on"
doha_expect usb_limit_restored "$(cat "$t/lim")" ratelimit
# bracketed form "on [ratelimit]"-style: the bracketed word is restored
mkd "off [on] x"; ul sh "$usb"; doha_expect usb_limit_bracket_restored "$(cat "$t/lim")" on
# no limit file: no file is created, lines still copied
mkd x; rm "$t/lim"; ul sh "$usb"; rc=$?
doha_expect usb_no_limit_file "$rc$([ -e "$t/lim" ] && echo created)$(wc -l < "$t/kmsg")" 07
# cap of 60 lines, cut to 200 characters
mkd ratelimit; : > "$t/dmesg.in"
i=0; while [ $i -lt 70 ]; do echo "dwc3 line $i $(printf 'x%.0s' $(seq 1 250))" >> "$t/dmesg.in"; i=$((i + 1)); done
ul sh "$usb"
doha_expect usb_cap_60 "$(wc -l < "$t/kmsg")" 60
doha_expect usb_cap_first_last "$(head -1 "$t/kmsg" | cut -d' ' -f1-4)|$(tail -1 "$t/kmsg" | cut -d' ' -f1-4)" "early-usb: dwc3 line 0|early-usb: dwc3 line 59"
doha_expect usb_cut_200 "$(head -1 "$t/kmsg" | wc -c)" $((200 + 11 + 1))
# nothing matches: nothing written, still exit 0
mkd ratelimit; echo "nothing here" > "$t/dmesg.in"; ul sh "$usb"; doha_expect usb_no_match "$?$(wc -c < "$t/kmsg")" 00
doha_expect usb_defaults "$(grep -c 'DOHA_PRINTK_DEVKMSG:-/proc/sys/kernel/printk_devkmsg\|DOHA_KMSG:-/dev/kmsg' "$usb")" 2
# restore on INT/TERM/HUP mid-copy, bare and under nohup. The stub dmesg blocks
# while $T/hang exists; set -m so the background job does not ignore SIGINT.
cat > "$t/bin/dmesg" <<'D'
#!/bin/sh
echo "limit-during-dmesg=$(cat "$DOHA_PRINTK_DEVKMSG" 2>/dev/null)" > "$T/during"
if [ -e "$T/hang" ]; then : > "$T/started"; while [ -e "$T/hang" ]; do /bin/sleep 0.1; done; fi
cat "$T/dmesg.in"
D
usig() { # signal prefix(""|nohup)
	mkd ratelimit; echo "dwc3 x" > "$t/dmesg.in"; : > "$t/hang"; rm -f "$t/started" "$t/pid"
	( set -m; T=$t PATH=$t/bin:$PATH DOHA_PRINTK_DEVKMSG=$t/lim DOHA_KMSG=$t/kmsg $2 sh "$usb" > /dev/null 2>&1 &
	  echo $! > "$t/pid"; wait ) 2> /dev/null &
	local i=0; while [ ! -e "$t/started" ] && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i + 1)); done
	local during; during=$(cat "$t/lim")
	kill -$1 "$(cat "$t/pid")"
	i=0; while kill -0 "$(cat "$t/pid")" 2> /dev/null && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i + 1)); done
	rm -f "$t/hang"; wait
	echo "$during|$(cat "$t/lim")|$(kill -0 "$(cat "$t/pid")" 2> /dev/null && echo alive)"
}
for sg in INT TERM HUP; do
	doha_expect "usb_restore_on_$sg" "$(usig $sg '')" "on|ratelimit|"
	doha_expect "usb_restore_on_${sg}_nohup" "$(usig $sg nohup)" "on|ratelimit|"
done
doha_summary "rootdir test helpers selftest"
