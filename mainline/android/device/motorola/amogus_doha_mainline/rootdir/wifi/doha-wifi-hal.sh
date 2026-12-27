#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#186): init starts the Wi-Fi HAL
# when this is done (doha-wifi.rc), i.e. only once wlan0 exists. The HAL's legacy part (goldfish's nl80211 one,
# BOARD_WLAN_DEVICE := emulator) lists the interfaces that exist when
# Wi-Fi is started and never looks again, and wlan0 only appears once the
# modem's WLAN firmware is up (~55 s after boot on the test unit; the
# framework started Wi-Fi ~20 s later). On a phone whose modem comes up
# later, the boot-time enable would fail until Wi-Fi is toggled. While
# this waits, the framework waits for the IWifi service. After 90 s
# without wlan0 (no modem, no WLAN firmware) the HAL starts anyway, and
# Wi-Fi fails to enable as it would without the wait.
# DOHA_WIFI_NET / DOHA_WIFI_IW override the paths for the host selftest
# (android/tests/doha-wifi-hal-selftest.sh); unset, they are the real ones.
net=${DOHA_WIFI_NET:-/sys/class/net}
iw=${DOHA_WIFI_IW:-/vendor/bin/iw}
i=0
while [ ! -e "$net/wlan0" ] && [ "$i" -lt 180 ]; do
	sleep 0.5
	i=$((i + 1))
done
if [ -e "$net/wlan0" ]; then
	echo "doha-wifi-hal: wlan0 present (waited $((i / 2)) s), the Wi-Fi HAL can start"
	# Soft AP next to the station (#255). goldfish's legacy HAL can't create
	# interfaces and only accepts netdevs that exist, so make the AP's now.
	# Best effort: whatever fails here, Wi-Fi as a station is unaffected
	# (no set -e, the HAL starts either way). Needs ath10k to allow a
	# second vdev (it does: STA+AP on one channel, 4 vdevs).
	# Every netdev ath10k makes starts with wlan0's address, and mac80211
	# refuses to bring a second one up on it ("Name not unique on
	# network", seen with a p2p0 in #255). Give wlan1 a locally
	# administered address derived from wlan0's (first octet ^ 0x04, |0x02).
	base=$(cat "$net/wlan0/address" 2>/dev/null)
	case "$base" in
	[0-9a-fA-F][0-9a-fA-F]:*:*:*:*:*) ;;
	*)	echo "doha-wifi-hal: wlan0 address unreadable ('$base'), no wlan1"
		base= ;;
	esac
	if [ -n "$base" ] && [ ! -e "$net/wlan1" ]; then
		o0=$((0x${base%%:*}))
		rest=${base#*:}
		mac_ap=$(printf '%02x' $(((o0 ^ 0x04) | 0x02)))":$rest"
		phy=
		for w in $("$iw" dev wlan0 info 2>/dev/null | while read -r k v; do
			[ "$k" = wiphy ] && echo "$v"
		done); do phy="phy$w"; done
		if "$iw" phy "${phy:-phy0}" interface add wlan1 type __ap addr "$mac_ap"; then
			echo "doha-wifi-hal: created wlan1 (AP) on ${phy:-phy0}"
		else
			echo "doha-wifi-hal: could not create wlan1, hotspot alongside Wi-Fi unavailable"
		fi
	fi
	# Wi-Fi Direct (#255): no p2p0 netdev. wpa_supplicant makes the
	# P2P-device wdev p2p-dev-wlan0 itself and it is then the global P2P
	# interface; a p2p0 netdev next to it is registered as a plain station
	# interface and wpa_supplicant's addP2pInterface fails (code 1).
	# wifi.direct.interface=p2p-dev-wlan0 (device.mk) points the HAL and
	# framework at that wdev. ath10k vdevs: wlan0 + wlan1 + P2P device.
else
	echo "doha-wifi-hal: no wlan0 after 90 s, the Wi-Fi HAL starts anyway"
fi
# Not an exec of the HAL: SELinux lets only init start one (#231).
exit 0
