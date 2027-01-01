#!/bin/bash
# Host selftest of rootdir/test/doha_stayon.sh (#1043): fake getprop, setprop,
# settings and svc that keep their state in files. No phone.
HERE=$(cd "$(dirname "$0")" && pwd)
S=$HERE/../device/motorola/amogus_doha_mainline/rootdir/test/doha_stayon.sh
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"
printf '#!/bin/sh\ncat "$ST/$1" 2> /dev/null; true\n' > "$T/bin/getprop"
printf '#!/bin/sh\necho "$2" > "$ST/$1"\n' > "$T/bin/setprop"
cat > "$T/bin/settings" <<'F'
#!/bin/sh
[ ! -e "$ST/broken" ] || { echo "cmd: Can't find service: settings" >&2; exit 20; }
case $1 in
get) cat "$ST/stay" 2> /dev/null || echo null ;;
put) [ ! -e "$ST/ro" ] || exit 1; echo "$4" > "$ST/stay" ;;
esac
F
printf '#!/bin/sh\n[ "$*" = "power stayon usb" ] && echo 2 > "$ST/stay"\n' > "$T/bin/svc"
chmod +x "$T/bin/"*
pass=0 fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else echo "FAIL $1: got '$2', expected '$3'"; fail=$((fail + 1)); fi; }
new() { ST=$T/$1; mkdir "$ST"; export ST; }
boot() { # [timer]: one boot of the image
	if [ -n "$1" ]; then echo "$1" > "$ST/ro.boot.doha.timeout"; else rm -f "$ST/ro.boot.doha.timeout"; fi
	PATH=$T/bin:$PATH DOHA_STAYON_KMSG=$ST/kmsg sh "$S"
}
stay() { cat "$ST/stay" 2> /dev/null || echo null; }

new timer; boot 7800; eq timer_sets "$(stay)" 2
boot; eq daily_after_timer "$(stay)" 0
echo 2 > "$ST/stay"; boot; eq later_user_2_kept "$(stay)" 2
boot 1800; boot; eq timer_again_then_daily "$(stay)" 0
new old; echo 2 > "$ST/stay"; boot; eq old_helper_reset "$(stay)" 0
eq old_helper_logged "$(grep -c '2 -> 0' "$ST/kmsg")" 1
for v in 15 7 1 0; do
	new "user$v"; echo $v > "$ST/stay"; boot; eq "user_${v}_kept" "$(stay)" $v
done
new devopt; boot 1800; echo 15 > "$ST/stay"; boot; eq devopt_after_timer_kept "$(stay)" 15
new fresh; boot; eq fresh_untouched "$(stay)" null
echo 2 > "$ST/stay"; boot; eq fresh_then_user_2_kept "$(stay)" 2
new broken; echo 2 > "$ST/stay"; touch "$ST/broken"; boot; eq broken_rc $? 1
rm "$ST/broken"; touch "$ST/ro"; boot; eq put_failed_rc $? 1
rm "$ST/ro"; boot; eq retried_next_boot "$(stay)" 0
echo "$pass passed, $fail failed"
[ $fail = 0 ]
