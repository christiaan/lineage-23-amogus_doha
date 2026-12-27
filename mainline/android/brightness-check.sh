#!/usr/bin/env bash
# Adaptive brightness on the phone (#225), run on the host over adb with a
# test image (adb root): brightness-check.sh [-s SERIAL]. Under a minute.
#
# The person: phone unlocked, face up on a table in a lit room (no direct
# sun), hands off; then do what the script says: cover the top of the
# screen (the light sensor, next to the front camera) with a hand, and
# take it away again.
#
# It turns adaptive brightness on, and reads the sensor's lux, Android's
# target brightness (dumpsys display) and the backlight's sysfs level while
# open, covered and open again, then whether the sensor is off with the
# screen off. Settings it changes are put back.
# Exit: 0 PASS, 1 FAIL, 2 could not test.
set -u
ADB=(adb)
[ "${1:-}" = -s ] && ADB=(adb -s "$2")
sh_() { timeout 10 "${ADB[@]}" shell "$@" </dev/null | tr -d '\r'; }
stop() { echo "NOT TESTED: $*"; exit 2; }

timeout 15 "${ADB[@]}" root >/dev/null 2>&1
timeout 15 "${ADB[@]}" wait-for-device || stop "no device"
[ "$(sh_ id -u)" = 0 ] || stop "no adb root"

mode=$(sh_ settings get system screen_brightness_mode)
bright=$(sh_ settings get system screen_brightness)
stay=$(sh_ settings get global stay_on_while_plugged_in)
put_back() { # namespace key value
	if [ "$3" = null ]; then sh_ settings delete "$1" "$2" >/dev/null
	else sh_ settings put "$1" "$2" "$3"; fi
}
restore() {
	sh_ input keyevent KEYCODE_WAKEUP
	put_back system screen_brightness_mode "$mode"
	put_back system screen_brightness "$bright"
	put_back global stay_on_while_plugged_in "$stay"
}
trap restore EXIT
trap 'exit 2' INT TERM HUP

sh_ svc power stayon true
sh_ input keyevent KEYCODE_WAKEUP
sh_ wm dismiss-keyguard
sh_ settings put system screen_brightness_mode 1

field() { printf '%s\n' "$dump" | grep -m1 -oE "$1=[^ ,]+" | cut -d= -f2; }
num() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?(E-?[0-9]+)?$ ]]; }
is() { awk "BEGIN { exit !($1) }"; }
low=999999 # lowest level seen with the screen on
read_now() { # label; sets lux, target, level
	dump=$(sh_ dumpsys display)
	lux=$(field mLastObservedLux)
	target=$(field mScreenAutoBrightness)
	level=$(sh_ 'cat /sys/class/backlight/*/brightness' | head -n1)
	echo "  $1: lux=${lux:-?} target=${target:-?} backlight=${level:-?}"
	num "${level:-x}" && [ "$level" -lt "$low" ] && low=$level
}
valid() { num "${lux:-x}" && num "${target:-x}" && num "${level:-x}"; }

echo "1. Leave the phone alone (8 s), sensor uncovered."
sleep 8
read_now open
# dumpsys display has other mState= lines before the controller's
state=$(printf '%s\n' "$dump" | grep -m1 -oE 'mState=AUTO_BRIGHTNESS_[A-Z_]+')
[ "$state" = mState=AUTO_BRIGHTNESS_ENABLED ] ||
	{ echo "FAIL: automatic brightness is not running (${state:-no controller in dumpsys display})"; exit 1; }
valid || { echo "FAIL: no lux, target or backlight value: the sensor delivers nothing"; exit 1; }
is "$lux >= 20" || stop "$lux lux uncovered: too dark to see a change (or the sensor reads low: compare with a lux meter)"
lux0=$lux target0=$target level0=$level

echo
echo ">>> COVER the top of the screen with your hand and HOLD it <<<"
ok=0 end=$((SECONDS + 25))
while [ $SECONDS -lt $end ]; do
	sleep 2
	read_now covered
	valid && is "$lux < $lux0 / 3 && $target < $target0 && $level < $level0 * 0.8" && { ok=1; break; }
done
[ $ok = 1 ] || { echo "FAIL: covered, the screen did not get darker (open: lux=$lux0 backlight=$level0)"; exit 1; }
sleep 2
read_now covered
level1=$level

echo
echo ">>> TAKE your hand AWAY <<<"
ok=0 end=$((SECONDS + 12))
while [ $SECONDS -lt $end ]; do
	sleep 2
	read_now open
	valid && is "$lux > $lux0 / 2 && $level > $level1 * 1.25" && { ok=1; break; }
done
[ $ok = 1 ] || { echo "FAIL: uncovered again, the screen did not get brighter (covered: backlight=$level1)"; exit 1; }

# 57 is the slider's minimum (setting 2): nothing may go below it
[ "$low" -ge 57 ] || { echo "FAIL: backlight went down to $low, below the minimum 57"; exit 1; }

sh_ input keyevent KEYCODE_SLEEP
sleep 3
dump=$(sh_ dumpsys display)
on=$(field mLightSensorEnabled)
[ "$on" = false ] || { echo "FAIL: screen off, but the light sensor is still on (mLightSensorEnabled=${on:-?})"; exit 1; }

echo "PASS: open ${lux0} lux / $level0, covered $level1, lowest $low; sensor off with the screen"
