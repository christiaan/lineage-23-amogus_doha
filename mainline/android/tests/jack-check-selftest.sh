#!/bin/bash
# Selftest of jack-check.sh (doha_android#224): the phone script with fake
# tools and a fake /proc in a temp dir. No phone, no sound.
# Files in $J (a fresh dir per case): ctl/<control> = value, plug =
# none|headset|headphones, vol, toneexit, peak, keys and flag files;
# log = every write and tone.
set -u
d=$(cd "$(dirname "$0")" && pwd)
. "$d/../lib/doha-test.sh"
t=$(mktemp -d) || exit 1
trap 'rm -rf "${t:?}"' EXIT
mkdir -p "$t/bin"
fake() { cat > "$t/bin/$1"; chmod +x "$t/bin/$1"; }
fake tinymix <<'F'
#!/bin/bash
p=$(cat "$J/plug")
if [ "$1" = -v ]; then
	case $2 in
	"Headphone Jack") [ "$p" = none ] && echo Off || echo On; exit ;;
	"Mic Jack") [ "$p" = headset ] && echo On || echo Off; exit ;;
	esac
	[ -e "$J/ctl/$2" ] || { echo "Invalid mixer control: $2" >&2; exit 2; }
	cat "$J/ctl/$2"; exit
fi
echo "W $1=$2" >> "$J/log"
case $1 in *"Digital Volume") [ "$2" -gt 84 ] && [ ! -e "$J/nolimit" ] && exit 22 ;; esac
echo "$2" > "$J/ctl/$1"
F
fake cmd <<'F'
#!/bin/bash
case "$1 $2" in
"audio get-stream-volume") echo "AudioManager.getStreamVolume(3) -> $(cat "$J/vol")" ;;
"audio set-device-volume") echo "V $4 dev $5" >> "$J/log"; [ -e "$J/volstuck" ] || echo "$4" > "$J/vol" ;;
"overlay lookup") cat "$J/overlay" ;;
esac
F
fake dumpsys <<'F'
#!/bin/bash
p=$(cat "$J/plug"); [ -e "$J/fwdeaf" ] && p=none
echo " Available output devices (2):"
echo '  1. Port ID: 2; "Speaker"; {AUDIO_DEVICE_OUT_SPEAKER, @:}'
[ $p = headset ] && echo '  2. Port ID: 9; "Wired Headset"; {AUDIO_DEVICE_OUT_WIRED_HEADSET, @:}'
[ $p = headphones ] && echo '  2. Port ID: 9; "Wired Headphones"; {AUDIO_DEVICE_OUT_WIRED_HEADPHONE, @:}'
echo; echo " Available input devices (1):"
echo '  1. Port ID: 3; "Built-In Mic"; {AUDIO_DEVICE_IN_BUILTIN_MIC, @:}'
[ $p = headset ] && echo '  2. Port ID: 8; "Wired Headset Mic"; {AUDIO_DEVICE_IN_WIRED_HEADSET, @:}'
printf '\n Hardware modules (1):\n   Declared: {AUDIO_DEVICE_OUT_WIRED_HEADSET, @:} {AUDIO_DEVICE_IN_WIRED_HEADSET, @:}\n'
F
fake getprop <<'F'
#!/bin/bash
cat "$J/hphprop"
F
fake dmesg <<'F'
#!/bin/bash
cat "$J/dmesg"
# a line that leaves the log after a few calls is no new error
[ ! -e "$J/rotate" ] || { echo x >> "$J/rotate"; [ "$(wc -l < "$J/rotate")" -gt 4 ] || echo "[ 5.0] qcom-soundwire a470000.soundwire: link failed to connect"; }
[ -e "$J/linkfail" ] && echo "[ $(date +%N)] qcom-soundwire a470000.soundwire: link failed to connect"
exit 0
F
fake doha_audiotest <<'F'
#!/bin/bash
if [ "$1" = record ]; then
	echo "record: channel 0 peak $(cat "$J/peak"), rms per 100 ms: 1"; echo "record: channel 1 peak 0, rms per 100 ms: 0"; sleep 1; exit 0
fi
echo "T $* l=$(cat "$J/ctl/RX INT0_1 MIX1 INP0") r=$(cat "$J/ctl/RX INT1_1 MIX1 INP0") vol=$(cat "$J/vol")" >> "$J/log"
h=$J/root/proc/asound/card0/pcm4p/sub0/status s=$J/root/proc/asound/card0/pcm1p/sub0/status
trap 'echo closed > "$h"; echo closed > "$s"; exit 0' TERM
if [ -e "$J/onspk" ]; then echo "state: RUNNING" > "$s"; else echo "state: RUNNING" > "$h"; fi
i=0; n=6; [ "$3" -gt 2 ] && n=60
while [ $i -lt $n ]; do
	sleep 0.1; i=$((i + 1))
	if [ -e "$J/pull" ] && [ $i = 12 ]; then
		echo none > "$J/plug"; [ -e "$J/stuck" ] || { echo closed > "$h"; echo "state: RUNNING" > "$s"; }
	fi
done
echo closed > "$h"; echo closed > "$s"; exit "$(cat "$J/toneexit")"
F
fake getevent <<'F'
#!/bin/bash
echo "E $*" >> "$J/log"
k=$(head -1 "$J/keys"); sed -i 1d "$J/keys"
[ -n "$k" ] && { echo "EV_KEY       $k            DOWN"; exit; }
exec sleep 5
F
new() { # a fresh phone: nothing plugged in, everything as it should be
	local c v
	J=$(mktemp -d "$t/case.XXXXXX") || exit 1; export J
	mkdir -p "$J/ctl" "$J/root/proc/asound/card0/"{pcm4p,pcm1p}/sub0 "$J/root/proc/bus/input" "$J/root/data/local/tmp" \
		"$J/root/sys/bus/platform/devices/a470000.soundwire/power"
	: > "$J/log"; : > "$J/dmesg"; : > "$J/keys"
	echo none > "$J/plug"; echo 5 > "$J/vol"; echo true > "$J/overlay"; echo ok > "$J/hphprop"; echo 0 > "$J/toneexit"; echo 4000 > "$J/peak"
	echo closed > "$J/root/proc/asound/card0/pcm4p/sub0/status"; echo closed > "$J/root/proc/asound/card0/pcm1p/sub0/status"
	echo suspended > "$J/root/sys/bus/platform/devices/a470000.soundwire/power/runtime_status"
	ln -s /proc/uptime "$J/root/proc/uptime"
	printf '           CPU0  CPU1\n 77:   3   4   msmgpio 107 Level  swr_wake_irq\n' > "$J/root/proc/interrupts"
	printf 'N: Name="gpio-keys"\nH: Handlers=event0\n\nN: Name="Motorola-doha Headset Jack"\nH: Handlers=kbd event5 \n' > "$J/root/proc/bus/input/devices"
	while IFS== read -r c v; do echo "$v" > "$J/ctl/$c"; done <<'C'
RX_RX0 Digital Volume=64
RX_RX1 Digital Volume=64
HPHL Volume=20
HPHR Volume=20
RX_CODEC_DMA_RX_0 Audio Mixer MultiMedia4=On
RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode1=Off
PRI_MI2S_RX Voice Mixer VoiceMMode1=Off
VoiceMMode1 Capture Mixer TX_CODEC_DMA_TX_3=On
RX INT0_1 MIX1 INP0=RX0
RX INT1_1 MIX1 INP0=RX1
TX SMIC MUX0=SWR_MIC2
ADC2 MUX=INP2
ADC2_MIXER Switch=On
ADC1_MIXER Switch=Off
C
}
# chk name rc regex args...: exit status and a line of the output
chk() {
	local n=$1 rc=$2 re=$3 r; shift 3
	PATH=$t/bin:$PATH DOHA_JACK_SELFTEST=1 JACK_ROOT=$J/root JACK_TICK=${TK:-0} timeout 60 bash "$d/../jack-check.sh" "$@" > "$J/out" 2>&1 < /dev/null; r=$?
	if [ $r = "$rc" ] && grep -qE "$re" "$J/out"; then doha_pass "$n"
	else doha_fail "$n: rc $r (want $rc), no '$re':"; cat "$J/out"; fi
}
eq() { if [ "$2" = "$3" ]; then doha_pass "$1"; else doha_fail "$1: '$2', want '$3'"; fi; }

new; chk status_ok 0 'VERDICT: PASS \(status\)' status
eq status_no_sound "$(grep -c '^[TV]' "$J/log")" 0
new; touch "$J/nolimit"; chk status_no_limit 1 'FAIL RX_RX0 Digital Volume: took a value above' status
eq status_no_limit_put_back "$(cat "$J/ctl/RX_RX0 Digital Volume")" 64
new; echo 70 > "$J/ctl/RX_RX1 Digital Volume"; chk status_gain_wrong 1 "FAIL RX_RX1 Digital Volume is '70'" status
new; echo off > "$J/hphprop"; chk status_init_failed 1 "hph is 'off'" status
new; echo false > "$J/overlay"; chk status_overlay 1 "FAIL config_useDevInput" status
new; echo > "$J/root/proc/interrupts"; chk status_no_wake_irq 1 'no swr_wake_irq' status
new; echo "wcd: missing qcom,mbhc-buttons" > "$J/dmesg"; chk status_dmesg 1 'missing qcom' status
new; echo active > "$J/root/sys/bus/platform/devices/a470000.soundwire/power/runtime_status"; chk status_bus_awake 1 "is 'active' when idle" status
new; : > "$J/root/proc/bus/input/devices"; chk status_no_input 1 'no input device' status
new; mv "$J/ctl/RX_RX0 Digital Volume" "$J/gone"; chk old_kernel 1 'no headphone controls' status

new; echo headset > "$J/plug"; chk plug_headset 0 'headset microphone connected' plug
new; echo headphones > "$J/plug"; chk plug_headphones 0 'WIRED_HEADPHONE connected' plug
new; echo headset > "$J/plug"; touch "$J/fwdeaf"; chk plug_framework_deaf 1 'FAIL framework: no AUDIO_DEVICE_OUT_WIRED_HEADSET' plug
new; chk plug_nothing 3 'no plug seen' plug 2

TK=0.3
new; echo headset > "$J/plug"; chk tone_ok 0 'VERDICT: PASS' tone
eq tone_sides_and_level "$(sed -n 's/^T .*-a \(-[0-9]*\) l=/\1 /p' "$J/log" | tr '\n' '|')" "-40 RX0 r=ZERO vol=10|-40 ZERO r=RX1 vol=10|-40 RX0 r=RX1 vol=10|"
eq tone_restored "$(cat "$J/vol") $(cat "$J/ctl/RX INT0_1 MIX1 INP0") $(cat "$J/ctl/RX INT1_1 MIX1 INP0")" "5 RX0 RX1"
eq tone_device "$(grep '^V' "$J/log" | tr '\n' '|')" "V 10 dev 4|V 5 dev 4|"
new; echo headphones > "$J/plug"; echo 84 > "$J/ctl/RX_RX1 Digital Volume"; chk tone_refuses_loud 2 'no sound played' tone
eq tone_refuses_loud_silent "$(cat "$J/log")" ""
new; echo headset > "$J/plug"; touch "$J/volstuck"; chk tone_refuses_volume 2 'no sound played' tone
eq tone_refuses_volume_silent "$(grep -c '^T' "$J/log")" 0
new; echo headset > "$J/plug"; touch "$J/onspk"; chk tone_on_speaker 1 'left: PCM device 4 is not running' tone
new; echo headset > "$J/plug"; echo 1 > "$J/toneexit"; chk tone_tool_fails 1 'doha_audiotest failed' tone
new; chk tone_unplugged 2 'nothing in the jack' tone

new; echo headset > "$J/plug"; chk mic_ok 0 'speech level: peak 4000' mic
new; echo headset > "$J/plug"; echo 40 > "$J/peak"; chk mic_silent 1 'peak 40 of' mic
new; echo headset > "$J/plug"; echo SWR_MIC0 > "$J/ctl/TX SMIC MUX0"; chk mic_wrong_mic 1 "TX SMIC MUX0 is 'SWR_MIC0'" mic
new; echo headphones > "$J/plug"; chk mic_no_mic 2 'no headset' mic

new; printf 'KEY_MEDIA\nKEY_VOLUMEUP\n' > "$J/keys"; chk buttons_ok 0 '1 KEY_VOLUMEUP' buttons 2
eq buttons_node "$(grep -c '^E -lq -c 1 /dev/input/event5' "$J/log")" "$(grep -c '^E' "$J/log")"
new; echo KEY_VOLUMEUP > "$J/keys"; chk buttons_wrong 1 'no KEY_MEDIA' buttons 2
new; chk buttons_none 3 'no key seen' buttons 1

new; echo headset > "$J/plug"; echo On > "$J/ctl/RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode1"; chk call_ok 0 'VERDICT: PASS' call
new; echo headset > "$J/plug"; echo On > "$J/ctl/PRI_MI2S_RX Voice Mixer VoiceMMode1"; chk call_on_speaker 1 'VERDICT: FAIL \(call, 2\)' call

new; echo headset > "$J/plug"; touch "$J/pull"; chk unplug_ok 0 'went on on the speaker' unplug 20
eq unplug_volume_by_device "$(grep '^V' "$J/log" | tail -1)" "V 5 dev 4"
new; echo headset > "$J/plug"; touch "$J/pull" "$J/stuck"; chk unplug_stuck 1 'speaker.s device is not running' unplug 20
new; echo headset > "$J/plug"; chk unplug_not_pulled 3 'no unplug seen' unplug 3

bus() { # a fresh phone with the runtime PM files that `bus` changes
	local f
	new; for f in bus/platform/devices/{audio-codec,a450000.soundwire,a470000.soundwire} bus/soundwire/devices/{sdw:3:0,sdw-master-3-0}; do
		f=$J/root/sys/$f/power; mkdir -p "$f"; echo 3000 > "$f/autosuspend_delay_ms"; echo suspended > "$f/runtime_status"; echo auto > "$f/control"
	done
}
back() { cat "$J"/root/sys/bus/*/devices/*/power/{autosuspend_delay_ms,control} | sort -u | tr '\n' ' '; }
bus; chk bus_ok 0 'VERDICT: PASS \(bus\)' bus 2
eq bus_put_back "$(back)" "3000 auto "
eq bus_no_sound "$(grep -c '^[TV]' "$J/log")" 0
bus; touch "$J/linkfail"; chk bus_link_failed 1 'FAIL the link did not start: [1-9].* [1-9] at a recording' bus 2
eq bus_failed_put_back "$(back)" "3000 auto "
bus; : > "$J/rotate"; chk bus_line_rotated 0 'PASS the link came up each time' bus 2
bus; echo on > "$J/root/sys/bus/platform/devices/audio-codec/power/control"; chk bus_control_on 0 'VERDICT: PASS' bus 1
eq bus_control_put_back "$(cat "$J/root/sys/bus/platform/devices/audio-codec/power/control")" on
bus; echo active > "$J/root/sys/bus/platform/devices/a470000.soundwire/power/runtime_status"; chk bus_stuck 1 "stayed 'active' 3 times" bus 40
bus; echo error > "$J/root/sys/bus/soundwire/devices/sdw:3:0/power/runtime_status"; chk bus_pm_error 1 'sdw:3:0 has a runtime PM error' bus 1
bus; echo 0 > "$J/peak"; chk bus_mic_dead 1 'recording is empty' bus 1
bus; echo 'state: RUNNING' > "$J/root/proc/asound/card0/pcm1p/sub0/status"; chk bus_busy 2 'something plays or records' bus 1
eq bus_busy_untouched "$(back)" "3000 auto "

new; chk usage_none 2 usage
new; chk usage_bad 2 usage wat
new; chk usage_secs 2 usage plug 0x
doha_summary jack-check
