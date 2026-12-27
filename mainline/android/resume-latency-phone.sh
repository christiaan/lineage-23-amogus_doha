#!/system/bin/sh
# Runs ON the phone as root (pushed and started by resume-latency-check.sh; doha_android#302,
# backlog 737). POSIX sh, toybox tools only. The phone is NEVER suspended: cable in, phone awake
# (a wake lock is held). Writes nothing to charge_control, rtc0/wakealarm or the power state node.
#   resume-latency-phone.sh check            prints OK, "NOTPAUSED ..." (exit 0) or REFUSED <why> (exit 3)
#   resume-latency-phone.sh start <logdir> <minutes>
# The pause (battery above 4.3 V, docs/mainline/PMI632-CHARGER.md) ends by itself some minutes
# later ("charging resumed"; p1223q-1: paused 196.1 s, resumed 436.7 s). start samples every
# INTERVAL s (2): st1 low 3 bits (charger `regs`), the USB node's current_now, battery status and
# current_now, and the kernel timestamp of the newest "charging resumed" line in `dmesg | tail`.
# It stops after <minutes> (cap 60) or WINDOW_S (30) s after a new resumed line appears.
# Log <logdir>/resume.log: "E START <clk> <base_resumed_ts|-> <kernel|boottime|->", "S <clk> <st1|->
# <usb_cur|-> <status> <bat_cur|-> <resumed_ts|->", "E END <clk> <reason>" (reason timeout, resumed,
# killed, noclock, nolock). <logdir>/state is running|done|stopped (TERM/HUP/INT) or REFUSED/NOTPAUSED/
# INCONCLUSIVE <why>; <logdir>/pid is this script's pid (the host kills it by that pid).
# Clock <clk>: the dmesg timestamps are the kernel clock, which does NOT count suspend time; /proc/uptime
# is CLOCK_BOOTTIME, which does. After any earlier suspend since boot the two differ by the suspended
# time, so comparing a boottime sample with a dmesg stamp would overstate the latency (false FAIL).
# The samples therefore use the kernel clock too: the "now at N nsecs" line of /proc/timer_list
# (CLOCK_MONOTONIC, also without suspend time), whole seconds. The phone is awake (wake lock) for the
# whole run, so both clocks advance together while measuring. If timer_list is unreadable the samples
# fall back to boottime and E START says so: the host then reports a late st1 as INCONCLUSIVE, not FAIL.
# The loop's own wall-time bound (minutes) always uses /proc/uptime. Android's mksh `$(( ))` and `test`
# are 32 bit: every number here is whole seconds (< 2^31).
# Exit: 0 done or not paused, 1 killed, 3 refused or inconclusive (no wake lock, no clock).
# Env (defaults): CHG_PS=/sys/class/power_supply UPTIME=/proc/uptime KCLOCK=/proc/timer_list DMESG=dmesg SLEEP=sleep
#   INTERVAL=2 WINDOW_S=30 WAKE_LOCK=/sys/power/wake_lock WAKE_UNLOCK=/sys/power/wake_unlock
CHG_PS=${CHG_PS:-/sys/class/power_supply}; UPTIME=${UPTIME:-/proc/uptime}; DMESG=${DMESG:-dmesg}
KCLOCK=${KCLOCK:-/proc/timer_list}; SLEEP=${SLEEP:-sleep}; INTERVAL=${INTERVAL:-2}; WINDOW_S=${WINDOW_S:-30}
WAKE_LOCK=${WAKE_LOCK:-/sys/power/wake_lock}; WAKE_UNLOCK=${WAKE_UNLOCK:-/sys/power/wake_unlock}
CHG=""; BAT=""; LOGDIR=""; CLOCK=boottime; ENDED=""

node_of() { for n in "$CHG_PS"/*; do [ -f "$n/type" ] && [ "$(cat "$n/type" 2>/dev/null)" = "$1" ] && { echo "$n"; return; }; done; }
rd() { cat "$1" 2>/dev/null || echo -; }
up() { cut -d' ' -f1 "$UPTIME" 2>/dev/null | cut -d. -f1; }
st1() { # low 3 bits of st1 from the regs line, or -
	r=$(rd "$CHG/regs" | tr ' ' '\n' | sed -n 's/^st1=//p' | head -1)
	case $r in ''|*[!0-9a-fA-F]*) echo -; return ;; esac
	echo $((0x$r & 7))
}
# kernel timestamp (integer s) of the newest "charging resumed" line in dmesg's tail, or -
rts() { r=$($DMESG 2>/dev/null | tail -n 300 | grep 'charging resumed' | tail -n 1 | sed -n 's/^\[ *\([0-9]*\)\..*/\1/p'); echo "${r:--}"; }
# 1 when the last charging paused/resumed line says paused
paused_by_log() { l=$($DMESG 2>/dev/null | tail -n 300 | grep -E 'charging (paused|resumed)' | tail -n 1); case $l in *'charging paused'*) return 0 ;; esac; return 1; }
preflight() {
	CHG=$(node_of USB); BAT=$(node_of Battery)
	[ -n "$CHG" ] && [ -n "$BAT" ] || { echo "REFUSED no USB or Battery node"; return 3; }
	[ "$(rd "$CHG/online")" = 1 ] || { echo "REFUSED cable out (USB online=$(rd "$CHG/online")): the latency only means something on the charger"; return 3; }
	if [ "$(st1)" = 7 ] || paused_by_log; then echo OK; else echo "NOTPAUSED not paused, nothing to measure (st1=$(st1), no recent 'charging paused' in dmesg)"; fi
}
# kernel clock in whole seconds (nanoseconds with the last 9 digits cut: stays below 2^31), or fails
kc() { v=$(sed -n 's/^now at \([0-9]*\) nsecs.*/\1/p' "$KCLOCK" 2>/dev/null | head -1); case $v in ''|*[!0-9]*) return 1 ;; esac
	if [ ${#v} -gt 9 ]; then echo "${v%?????????}"; else echo 0; fi; }
clk() { if [ "$CLOCK" = kernel ]; then kc; else up; fi; }
isnum() { case $1 in ''|*[!0-9]*) return 1 ;; esac; return 0; }
sample() { c=$(clk); echo "S ${c:--} $(st1) $(rd "$CHG/current_now") $(rd "$BAT/status" | tr " " _) $(rd "$BAT/current_now") $1" >> "$LOGDIR/resume.log"; }
release() { { echo resume-latency > "$WAKE_UNLOCK"; } 2>/dev/null; }
# end <reason> <state>: one E END line, state file, once (a second call is a no-op)
end() { [ -z "$ENDED" ] || return 0; ENDED=1
	c=$(clk); echo "E END ${c:--} $1" >> "$LOGDIR/resume.log"; echo "$2" > "$LOGDIR/state"; }
# bail <reason> <state text>: refuse to measure; the log still says why, so the host can tell
bail() { echo "E START - - -" > "$LOGDIR/resume.log"; ENDED=""; end "$1" "$2"; echo "$2"; exit 3; }
onsig() { end killed stopped; release; exit 1; }

case ${1:-} in
check) preflight; rc=$?; exit $rc ;;
start)
	LOGDIR=$2; mins=${3:-15}; mkdir -p "$LOGDIR" || exit 1
	echo $$ > "$LOGDIR/pid"
	case $mins in ''|*[!0-9]*|0*) mins=15 ;; esac
	[ ${#mins} -le 3 ] || mins=60
	[ "$mins" -ge 1 ] || mins=15; [ "$mins" -le 60 ] || mins=60
	preflight > "$LOGDIR/state"; rc=$?; pre=$(cat "$LOGDIR/state"); echo "$pre"
	[ $rc = 0 ] || exit 3
	case $pre in NOTPAUSED*) exit 0 ;; esac
	trap release EXIT; trap onsig TERM HUP INT
	# take the wake lock and read it back: without it the phone may suspend and the samples would
	# measure suspend, not the charger
	{ echo resume-latency > "$WAKE_LOCK"; } 2>/dev/null
	case " $(cat "$WAKE_LOCK" 2>/dev/null | tr '\n' ' ') " in *' resume-latency '*) ;; *) bail nolock "INCONCLUSIVE wake lock not held" ;; esac
	start=$(up); isnum "$start" || bail noclock "INCONCLUSIVE /proc/uptime unreadable"
	if kc > /dev/null; then CLOCK=kernel; fi
	deadline=$((start + mins * 60)); stop=""
	base=$(rts)
	c=$(clk); echo "E START ${c:--} $base $CLOCK" > "$LOGDIR/resume.log"; echo running > "$LOGDIR/state"
	reason=timeout
	while :; do
		u=$(up); isnum "$u" || { reason=noclock; break; }
		[ "$u" -lt "$deadline" ] || break
		r=$(rts); sample "$r"
		if [ "$r" != - ] && [ "$r" != "$base" ]; then
			[ -n "$stop" ] || stop=$((u + WINDOW_S))
			u=$(up); isnum "$u" || { reason=noclock; break; }
			[ "$u" -ge "$stop" ] && { reason=resumed; break; }
		fi
		$SLEEP "$INTERVAL"
	done
	end "$reason" done
	[ "$reason" != noclock ] || { echo "INCONCLUSIVE clock unreadable"; exit 3; } ;;
*) echo "usage: $0 check | start <logdir> <minutes>" >&2; exit 2 ;;
esac
