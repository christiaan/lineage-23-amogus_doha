#!/system/bin/sh
# doha-adbwifi: adb over Wi-Fi on a suspending phone (doha_android#220).
# Pure toybox sh (grep, sed, printf, sleep) plus iw (/system/bin/iw, in
# the amogus_doha_mainline product) and ip.
#
#   doha-adbwifi.sh        run: arm WoWLAN once wlan0 has an IPv4 address,
#                          re-arm when it changes, hold a wakelock while an
#                          adb TCP session is open
#   doha-adbwifi.sh off    put back the supplicant's WoWLAN triggers, drop the wakelock (run by init
#                          after "stop", see the .rc below)
#
# Started by init when persist.vendor.doha.adbwifi=1. Needs the kernel patch
# "wifi: ath10k: keep the system awake briefly after a WoW wake"
# (mainline/patches/0077): it holds the system up for 2 s after a pattern
# wake, long enough for this loop (1 s poll) to see the new connection.
# adbd itself must listen on 5555 (adb tcpip 5555 / service.adb.tcp.port).
#
# WoWLAN trigger, in 802.3 frame offsets (iw "offset+pattern", "-" is a
# wildcard byte). ath10k converts them to native-wifi frames itself
# (wow.c: offset >= 14 gets +18 = 802.11 3-address header 24 + LLC/SNAP 8
# - Ethernet header 14; offset < 14 goes through
# ath10k_wow_convert_8023_to_80211, which maps the ethertype at 12 to the
# SNAP type at 30):
#   disconnect      wake on deauth/disassoc, so a missed group rekey
#                   doesn't leave the phone off the network
#   36+15:b3        TCP destination port 5555 in IPv4 without options:
#                   14 (Ethernet) + 20 (IPv4) + 2 (TCP source port) = 36.
#                   Matches SYNs and data alike. IPv6 would be 56+15:b3
#                   (14 + 40 + 2), not armed: adb connect uses IPv4 here.
#   12+08:06:-x6:00:01:-x16:<ip>
#                   ARP request for our IPv4 address: ethertype 0806 at
#                   12-13, htype/ptype/hlen/plen 14-19 (wildcards), opcode
#                   0001 at 20-21, sender MAC+IP and target MAC 22-37
#                   (wildcards), target IP at 38-41. 30 bytes. Mainline
#                   ath10k has no ARP offload: without this a host whose
#                   ARP entry expired can't reach the sleeping phone.
#   12+88:8e        EAPOL (ethertype 888e): the AP's group key handshake
#                   wakes the host, which answers it (no GTK rekey offload).
#
# Wakelock: "adbwifi" in /sys/power/wake_lock while /proc/net/tcp or tcp6
# has a socket in state 01 (ESTABLISHED) whose local address is wlan0's
# current IPv4 or IPv6 address (also the IPv4-mapped form adbd's dual-stack
# socket shows in tcp6) and local port 5555 (15B3); a session over rmnet,
# USB or lo doesn't count. Released 60 s after the last one is gone.
#
# Firewall (#254): adbd listens on every interface, rmnet_data* (mobile
# data) included. While this runs, chain doha_adb in filter INPUT
# (iptables and ip6tables) drops TCP port 5555 from every interface but
# wlan0 and lo. Needs no sepolicy: the script runs in the permissive su
# domain (doha-test.rc, test product only), like iw. It is re-checked every
# 10 s because netd may rebuild the filter table after this started; "off"
# removes it. Without an iptables binary only the log line "no iptables"
# shows, and the host-side no-mobile-data checks stay the guard. Adb over
# a USB network function (ncm/rndis) on port 5555 is dropped too. The sleeps count
# CLOCK_MONOTONIC (stopped in suspend); the timeout uses /proc/uptime
# (CLOCK_BOOTTIME), as doha_timeout.sh does.
IDLE=${DOHA_ADBWIFI_IDLE:-60}
# Digits only, at most 5: the phone's shell arithmetic and [ -ge ] are 32-bit
# signed (#256), and a text or huge value would make the release test fail
# for good, keeping the wakelock held. Anything else falls back to 60.
case $IDLE in ''|*[!0-9]*|??????*) IDLE=60 ;; esac
LOCK=adbwifi
WL=${DOHA_SYS:-/sys}/power/wake_lock
WUL=${DOHA_SYS:-/sys}/power/wake_unlock

log() { echo "doha-adbwifi: $*" >> "${DOHA_KMSG:-/dev/kmsg}" 2> /dev/null; }
now() { read up _ < "${DOHA_PROC:-/proc}/uptime"; echo "${up%.*}"; }
phy() { cat "${DOHA_SYS:-/sys}/class/net/wlan0/phy80211/name" 2> /dev/null; }

ipv4() { ip -4 addr show wlan0 2> /dev/null | sed -n 's/^ *inet \([0-9.]*\)\/.*/\1/p' | head -n 1; }

arm() { # ipv4 address
	local p ip_hex arp
	p=$(phy)
	[ -n "$p" ] || return 1
	ip_hex=$(echo "$1" | sed 's/\./ /g' | { read a b c d; printf '%02x:%02x:%02x:%02x' $a $b $c $d; })
	arp="12+08:06:-:-:-:-:-:-:00:01:-:-:-:-:-:-:-:-:-:-:-:-:-:-:-:-:$ip_hex"
	iw phy "$p" wowlan disable 2> /dev/null
	if iw phy "$p" wowlan enable disconnect patterns 36+15:b3 "$arp" 12+88:8e; then
		log "armed $p for $1"
	else
		log "arming $p for $1 failed"
		return 1
	fi
}

# wlan0's IPv6 addresses as /proc/net/tcp6 shows them (32 hex digits, four
# little-endian 32-bit words, upper case), one per line.
ipv6hex() {
	local a g h t hn tn zeros hi lo hex
	for a in $(ip -6 addr show wlan0 2> /dev/null | sed -n 's/^ *inet6 \([0-9a-fA-F:]*\)\/.*/\1/p'); do
		case $a in *::*) h=${a%%::*}; t=${a#*::} ;; *) h=$a; t= ;; esac
		set -- $(echo "$h" | tr ':' ' '); hn=$#; h=$*
		set -- $(echo "$t" | tr ':' ' '); tn=$#; t=$*
		zeros=
		while [ $((hn + tn)) -lt 8 ]; do zeros="$zeros 0"; hn=$((hn + 1)); done
		set -- $h $zeros $t
		[ $# -eq 8 ] || continue
		# 1-4 hex digits per group: a longer one would overflow the phone's
		# 32-bit $((0x..)) (#256) and give a wrong word; skip the address.
		for g in "$@"; do
			case $g in ''|*[!0-9a-fA-F]*|?????*) continue 2 ;; esac
		done
		hex=
		while [ $# -gt 0 ]; do
			hi=$((0x$1)); lo=$((0x$2)); shift 2
			hex=$hex$(printf '%02X%02X%02X%02X' $((lo & 255)) $((lo >> 8)) $((hi & 255)) $((hi >> 8)))
		done
		echo "$hex"
	done
}

# 1 if an adb TCP session is open on wlan0's own address: local port 5555
# and local address = wlan0's IPv4 (tcp), its IPv4-mapped form or one of its
# IPv6 addresses (tcp6). Line format:
# "  sl: local_addr:PORT rem_addr:PORT st ..." (hex, upper case)
adb_open() {
	local v4 a4 alt6
	v4=$(ipv4)
	alt6=$(ipv6hex | tr '\n' '|')
	if [ -n "$v4" ]; then
		a4=$(echo "$v4" | sed 's/\./ /g' | { read a b c d; printf '%02X%02X%02X%02X' $d $c $b $a; })
		grep -qE "^ *[0-9]+: $a4:15B3 [0-9A-F]+:[0-9A-F]{4} 01 " \
			"${DOHA_PROC:-/proc}/net/tcp" 2> /dev/null && return 0
		alt6=${alt6}0000000000000000FFFF0000$a4
	fi
	alt6=${alt6%|}
	[ -n "$alt6" ] || return 1
	grep -qE "^ *[0-9]+: ($alt6):15B3 [0-9A-F]+:[0-9A-F]{4} 01 " \
		"${DOHA_PROC:-/proc}/net/tcp6" 2> /dev/null
}

# Port 5555 only from wlan0 (and lo): chain doha_adb, hooked from INPUT.
FWJ="-p tcp --dport 5555 -j doha_adb"
fw_on() {
	local t
	for t in iptables ip6tables; do
		command -v $t > /dev/null 2>&1 || { log "no $t, port 5555 not restricted"; continue; }
		$t -w 5 -C INPUT $FWJ 2> /dev/null && continue
		$t -w 5 -N doha_adb 2> /dev/null
		if $t -w 5 -F doha_adb && $t -w 5 -A doha_adb -i lo -j RETURN &&
			$t -w 5 -A doha_adb -i wlan0 -j RETURN && $t -w 5 -A doha_adb -j DROP &&
			$t -w 5 -I INPUT 1 $FWJ; then
			log "$t: port 5555 dropped except wlan0/lo"
		else
			log "$t: restricting port 5555 failed"
		fi
	done
}
fw_off() {
	local t
	for t in iptables ip6tables; do
		command -v $t > /dev/null 2>&1 || continue
		while $t -w 5 -D INPUT $FWJ 2> /dev/null; do :; done
		$t -w 5 -F doha_adb 2> /dev/null
		$t -w 5 -X doha_adb 2> /dev/null
	done
}

if [ "$1" = off ]; then
	p=$(phy)
	# Not "disable": without any trigger cfg80211 disconnects at each
	# suspend. These are the supplicant's (wpa_supplicant_overlay.conf).
	[ -n "$p" ] && { iw phy "$p" wowlan disable; iw phy "$p" wowlan enable disconnect magic-packet; }
	echo $LOCK > $WUL 2> /dev/null
	fw_off
	log "off"
	exit 0
fi

# A previous instance killed while holding the lock (init restarts the
# service) would leave it held for good: start from released.
echo $LOCK > $WUL 2> /dev/null
held=0
last=$(now)
armed_ip=
next_arm=0
next_fw=0
log "start (idle $IDLE s)"
while :; do
	ip=$(ipv4)
	# Retry a failed arm only every 10 s, so a Wi-Fi firmware that isn't
	# up yet doesn't fork iw and flood the kernel log every second.
	if [ -n "$ip" ] && [ "$ip" != "$armed_ip" ] && [ $(now) -ge $next_arm ]; then
		if arm "$ip"; then
			armed_ip=$ip
		else
			next_arm=$(( $(now) + 10 ))
		fi
	fi
	if [ $(now) -ge $next_fw ]; then
		fw_on
		next_fw=$(( $(now) + 10 ))
	fi
	if adb_open; then
		last=$(now)
		if [ $held = 0 ]; then
			echo $LOCK > $WL && held=1 && log "session open, holding"
		fi
	elif [ $held = 1 ] && [ $(( $(now) - last )) -ge $IDLE ]; then
		echo $LOCK > $WUL && held=0 && log "no session for $IDLE s, released"
	fi
	sleep 1
done
