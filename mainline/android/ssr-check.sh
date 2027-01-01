#!/bin/bash
# Modem subsystem restart (SSR) check for #328, with patch 0222 (IPA power
# held at every modem boot). Host script, talks to the phone with adb.
#
#   ssr-check.sh [check]   read-only preflight (default)
#   ssr-check.sh go [--wifi-on|--wifi-race]  preflight again, then ONE modem restart
#   ssr-check.sh selftest  fake-adb host test, touches no phone
#
# `go` resets the modem (and on an unfixed kernel the whole SoC: that is
# the #328 bug). Run it only when the owner said so (in the chat is enough);
# it refuses unless the preflight passes.
#
# Preflight (all must pass):
#   - 0222 present: /sys/module/ipa/parameters/ssr_debug exists (that
#     parameter is added by 0222 only; 0222's dmesg lines "ssr-dbg ..."
#     appear once it is set to 1, `go` sets it)
#   - IPA runtime_status and the modem remoteproc (found by name) are
#     readable, and the modem is `running`
#   - no active call (every mCallState=0 in telephony.registry)
#   - mobile data off: no ni{MOBILE ... CONNECTED/CONNECTING and no
#     address on rmnet_data* (CLAUDE.md; IPv6 counts, fe80 does not)
#   - SIM operator printed (gsm.sim.operator.alpha). `go` refuses with the
#     othersim in, and with an EMPTY operator name unless gsm.sim.state
#     says no SIM is present (ABSENT/NOT_READY on every slot): an unloaded
#     SIM could be othersim. This script never turns data on.
# Trigger (go): Wi-Fi off (svc wifi disable; the first MODEM.md run is
#   Wi-Fi-off; `go --wifi-on` leaves Wi-Fi as it is instead, see below),
#   ssr_debug=1, a phone-side guard (below), then as root
#   echo "ssr-check: trigger <random id>" > /dev/kmsg
#   echo stop > /sys/class/remoteproc/<modem>/state
#   echo start > /sys/class/remoteproc/<modem>/state
# A failed `echo stop` or `echo start` (non-zero rc) is a FAIL.
# Post-check (within SSR_TIMEOUT s, default 60): the restart is PROVEN only
# by fresh dmesg lines after THIS run's marker (its random id: old runs in
# the ring buffer cannot count): "stopped remote processor <modem>" then
# "remote processor <modem> is now up". No marker or empty dmesg is
# INCONCLUSIVE (exit 3), never PASS. Also: the phone did not reset (adb
# back, uptime grew), modem remoteproc running, rmnet_data* back (only if up before the trigger),
# radio-hal-open running, Android's radio power state as before (#1029: twice the
# same, SSR_RADIO_S s apart, default 3), default data SIM as
# before, service state as before, no crash markers (panic,
# watchdog bite, fatal error, "ssr-dbg ... clock query: off"), and mobile
# data still off (else `svc data disable` and FAIL; never enabled here).
# Modem always started again: on every exit path (EXIT/INT/TERM/HUP) the
#   host writes `start` if the modem is not running. If adb is gone (the
#   host cannot), a detached phone-side sh, started BEFORE `stop`, writes
#   `start` after SSR_GUARD_S s (default SSR_TIMEOUT+45) while its flag file
#   /dev/ssr-check-<id>.flag still exists; the host removes the flag once the
#   modem is running (tmpfs: no persistent partition, no EFS is ever written).
# --wifi-on (go only; patch 0243's Wi-Fi-on case, MODEM.md): no `svc wifi
#   disable`, and Wi-Fi is not touched at the end either. Refused (exit 2,
#   nothing stopped) unless Wi-Fi is on and connected before the trigger.
#   The verdict then also needs Wi-Fi connected again within SSR_TIMEOUT s
#   after the restart (dumpsys connectivity: ni{WIFI ... CONNECTED). If
#   Android has not rejoined after SSR_JOIN_S s (default 20), the script joins
#   with `cmd wifi connect-network` using the test AP's ssid and passphrase
#   from /data/local/tmp/wpa2.conf on the phone (as wifi-key-check.sh): a
#   saved network without internet has autojoin off (#328). Without that
#   file the wait just runs to SSR_TIMEOUT.
# --wifi-race (go only; proves patch 0243's wait, MODEM.md "Which 0243 path
#   ran on p1229"): Wi-Fi off, then wait until wpa_supplicant has exited
#   (poll pidof, at least 5 s, at most SSR_WPA_T s, default 30: refused if it
#   stays), trigger, and `svc wifi enable` as soon as dmesg shows "remote
#   processor <modem> is now up" (polled every SSR_RACE_POLL s, default 0.1,
#   for at most 20 s; no later enable is a FAIL). Like --wifi-on it is refused
#   unless Wi-Fi is on and connected before. PASS needs, after the marker,
#   0243's "waiting for firmware ready" and then "device started after it",
#   no "config request rejected", and Wi-Fi connected again within
#   SSR_TIMEOUT s. No wait line: INCONCLUSIVE "race not hit" (Wi-Fi came up
#   after FW_READY: run again), not FAIL.
# Exit: 0 PASS, 1 FAIL, 2 refused (nothing changed), 3 INCONCLUSIVE.
# Env: ADB (default adb), ANDROID_SERIAL, SSR_TIMEOUT, SSR_POLL (s),
#   SSR_ADB_T (timeout of each adb call, default 20 s), SSR_WAIT_T
#   (wait-for-device, default 60 s), SSR_GUARD_S.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/doha-test.sh"
# `x &` and `nohup x` start with INT/HUP ignored and bash cannot trap those:
# re-exec once with the defaults so the traps below work.
doha_int_default "$@"
ADB=${ADB:-adb}
WIFION=0
RACE=0
RACE_EN=0
CMD=${1:-check}
case ${2:-} in
--wifi-race) [ "$CMD" = go ] && RACE=1 || { echo "usage: $0 [check|go [--wifi-on|--wifi-race]|selftest]"; exit 64; } ;;
--wifi-on) [ "$CMD" = go ] && WIFION=1 || { echo "usage: $0 [check|go [--wifi-on|--wifi-race]|selftest]"; exit 64; } ;;
'') ;;
*) echo "usage: $0 [check|go [--wifi-on|--wifi-race]|selftest]"; exit 64 ;;
esac
TIMEOUT=${SSR_TIMEOUT:-60}
JOIN_S=${SSR_JOIN_S:-20}; case $JOIN_S in ''|*[!0-9]*) JOIN_S=20 ;; esac
APCONF=/data/local/tmp/wpa2.conf
POLL=${SSR_POLL:-2}
RADIO_S=${SSR_RADIO_S:-3}
AT=${SSR_ADB_T:-20}
WAITT=${SSR_WAIT_T:-60}
RROOT=${SSR_RPROC_ROOT:-/sys/class/remoteproc}
FLAGDIR=${SSR_FLAGDIR:-/dev}
case $TIMEOUT in ''|*[!0-9]*) TIMEOUT=60 ;; esac
case $AT in ''|*[!0-9]*) AT=20 ;; esac
case $WAITT in ''|*[!0-9]*) WAITT=60 ;; esac
printf '%s' "$POLL" | grep -qE '^[0-9]+(\.[0-9]+)?$' || POLL=2
# GUARD_S goes into the phone-side guard loop (`[ $i -lt N ]` in mksh: 32-bit
# signed, a leading zero is octal, #256). A 10-digit value wraps negative and
# the guard would fire at once, so refuse before anything is stopped.
case ${SSR_GUARD_S:-0} in *[!0-9]*|?????????*|0?*) echo "REFUSED  SSR_GUARD_S='$SSR_GUARD_S': digits only, at most 8, no leading zero (phone shell is 32-bit)"; exit 2 ;; esac
case $TIMEOUT in ?????????*|0?*) echo "REFUSED  SSR_TIMEOUT='$TIMEOUT': at most 8 digits, no leading zero (phone shell is 32-bit)"; exit 2 ;; esac
# SSR_JOIN_S goes into $((SECONDS+JOIN_S)) after the trigger is armed: a leading
# zero is octal there (08 is an error), so refuse it up front like SSR_TIMEOUT.
case $JOIN_S in ?????????*|0?*) echo "REFUSED  SSR_JOIN_S='$JOIN_S': at most 8 digits, no leading zero"; exit 2 ;; esac
GUARD_S=${SSR_GUARD_S:-$((TIMEOUT+45))}
case $GUARD_S in ''|*[!0-9]*) GUARD_S=$((TIMEOUT+45)) ;; esac
# Sane range (#328): 0 ends the guard at once (only the 1 s guard-ok check races
# it), 99999999 never fires. It must outlast the post-check (default is
# SSR_TIMEOUT+45) and stay within an hour.
if [ "$GUARD_S" -le "$TIMEOUT" ] || [ "$GUARD_S" -gt 3600 ]; then
	echo "REFUSED  SSR_GUARD_S='$GUARD_S': must be greater than SSR_TIMEOUT ($TIMEOUT) and at most 3600"; exit 2
fi
fails=0
INCONC=0
say() { printf '%s\n' "$*"; }
ok() { say "PASS  $*"; }
bad() { say "FAIL  $*"; fails=$((fails+1)); }
inconc() { say "INCONCLUSIVE  $*"; INCONC=$((INCONC+1)); }
adbt() { timeout -k 2 "$AT" "$ADB" "$@"; }
A() { adbt shell "$@" 2>/dev/null | tr -d '\r'; }
adb_up() { [ "$(adbt get-state 2>/dev/null | tr -d '\r')" = device ]; }

rproc_list() { A "for r in $RROOT/remoteproc*; do echo \"\$(basename \$r) \$(cat \$r/name) \$(cat \$r/state)\"; done"; }
modem_line() { rproc_list | grep -iE ' [^ ]*(modem|mpss|4080000)[^ ]* ' | head -1; }
# data on? prints "<mobile entries> <rmnet addresses>"; non-zero exit when unreadable
data_counts() {
	local c ip n a
	c=$(A dumpsys connectivity); ip=$(A ip addr)
	[ -n "$c" ] && [ -n "$ip" ] || return 1
	n=$(printf '%s\n' "$c" | grep -E 'ni\{MOBILE' | grep -cE '(^|[^S])CONNECT(ED|ING)')
	a=$(printf '%s\n' "$ip" | awk '/^[0-9]+: /{r=($2 ~ /^rmnet_data/)} r && /^ +inet6? /{ if ($2 !~ /^fe80/) c++ } END{print c+0}')
	echo "$n $a"
}
# Wi-Fi connected? ("ni{WIFI[]...CONNECTED", not DISCONNECTED/CONNECTING)
wifi_connected() { A dumpsys connectivity | grep -E 'ni\{WIFI' | grep -qE '(^|[^S])CONNECTED'; }
net_list() { A 'ls /sys/class/net' | tr '\n' ' '; }
rmnet_up() { A 'ls /sys/class/net' | grep -c '^rmnet_data'; }
svc_state() { A 'dumpsys telephony.registry | grep -E "mServiceState"' | grep -oE 'mVoiceRegState=[0-9]+' | tr '\n' ' '; }

PF_GO=0
# SIM present? gsm.sim.state is "READY" or "ABSENT,ABSENT": absent only when
# every slot says ABSENT or NOT_READY.
# Android's view of the radio: 0 off, 1 on, 2 unavailable
radio_state() { A 'dumpsys telephony.registry | grep -E "mRadioPowerState="' | grep -oE 'mRadioPowerState=[0-9]+' | tr '\n' ' '; }
# The SIM Android uses for mobile data, -1 when none is set
data_sub() { A 'dumpsys isub | grep "^defaultDataSubId="' | grep -oE '^defaultDataSubId=-?[0-9]+' | head -1; }
no_sim_present() {
	local s=$1 e
	[ -n "$s" ] || return 1
	for e in $(printf '%s' "$s" | tr ',' ' '); do
		case $e in ABSENT|NOT_READY) ;; *) return 1 ;; esac
	done
	return 0
}
preflight() {
	local sim simst m ms calls dc
	if ! adb_up; then bad "no adb device"; return; fi
	sim=$(A getprop gsm.sim.operator.alpha); simst=$(A getprop gsm.sim.state)
	say "INFO  SIM operator: ${sim:-<none>} (state ${simst:-?})"
	# an SSR brings the modem up again and with it possibly mobile data; othersim data costs money
	if [ "$PF_GO" -eq 1 ]; then
		if printf '%s' "$sim" | grep -qi othersim; then bad "othersim in: refused (data on othersim costs money, a modem restart may bring data up; use the DataSIM)"
		elif [ -z "$(printf '%s' "$sim" | tr -d ', ')" ] && ! no_sim_present "$simst"; then
			bad "SIM operator name is empty but gsm.sim.state is '${simst:-?}' (a SIM may be loaded, maybe othersim): refused"
		fi
	fi
	if [ -n "$(A 'ls /sys/module/ipa/parameters/ssr_debug 2>/dev/null')" ]; then ok "0222 present (ipa.ssr_debug parameter exists)"
	else bad "0222 missing: /sys/module/ipa/parameters/ssr_debug does not exist (image without patch 0222)"; fi
	local ipa; ipa=$(A 'cat /sys/bus/platform/devices/5840000.ipa/power/runtime_status')
	if [ -n "$ipa" ]; then ok "IPA runtime_status: $ipa"; else bad "IPA runtime_status unreadable (no 5840000.ipa)"; fi
	m=$(modem_line)
	if [ -z "$m" ]; then bad "no modem remoteproc found by name (list: $(rproc_list | tr '\n' ';'))"
	else
		ms=${m##* }
		if [ "$ms" = running ]; then ok "modem remoteproc ${m%% *} (${m#* }) running"
		else bad "modem remoteproc not running: $m"; fi
	fi
	calls=$(A 'dumpsys telephony.registry | grep mCallState')
	if [ -z "$calls" ]; then bad "call state unreadable (no mCallState in telephony.registry)"
	elif printf '%s\n' "$calls" | grep -vqE 'mCallState=0'; then bad "call active or ringing: $(printf '%s' "$calls" | tr -s ' \n' ' ')"
	else ok "no active call (mCallState=0)"; fi
	if dc=$(data_counts); then
		if [ "${dc% *}" -eq 0 ] && [ "${dc#* }" -eq 0 ]; then ok "mobile data off (no MOBILE CONNECTED, no rmnet_data address)"
		else bad "mobile data ON: MOBILE entries=${dc% *}, rmnet_data addresses=${dc#* }: run svc data disable by hand (this script never does)"; fi
	else bad "mobile data state unknown (dumpsys or ip addr empty): treated as on"; fi
}


WIFI0=
RESTORED=0
ARMED=0
RP=
FLAG=
ID=
# data still off after the restart? never enables data; turns it off if on
data_recheck() {
	local dc k=0
	while :; do
		dc=$(data_counts) && break
		k=$((k+1)); [ "$k" -ge 3 ] && { dc=; break; }
		sleep "$POLL"
	done
	if [ -z "$dc" ]; then bad "mobile data state unknown after the restart (dumpsys or ip addr empty): treated as on"; return; fi
	if [ "${dc% *}" -eq 0 ] && [ "${dc#* }" -eq 0 ]; then ok "mobile data still off after the restart"
	else A 'svc data disable'
		bad "mobile data came ON after the restart (MOBILE entries=${dc% *}, rmnet_data addresses=${dc#* }); sent svc data disable. Check with the othersim rule in mind"; fi
}
# put back what `go` changed, on every exit path: modem started again if it
# is not running, ssr_debug=0, Wi-Fi only if it was on. Needs adb; without it
# the phone-side guard is the backstop.
restore() {
	[ "$ARMED" -eq 1 ] && [ "$RESTORED" -eq 0 ] || return 0
	if ! adb_up; then
		say "WARN  adb unreachable: could not restore the modem / ssr_debug=0 / Wi-Fi (Wi-Fi was ${WIFI0:-?}). The phone-side guard writes 'start' within ${GUARD_S}s if the modem is still stopped; if it stays down, reboot the phone"; return 0; fi
	RESTORED=1
	[ "$(A id -u)" = 0 ] || { adbt root >/dev/null 2>&1; timeout -k 2 "$WAITT" "$ADB" wait-for-device >/dev/null 2>&1; }
	local m ms k=0
	m=$(modem_line); ms=${m##* }
	if [ "$ms" != running ] && [ -n "$RP" ]; then
		say "WARN  modem remoteproc is '${ms:-unreadable}' at the end of the run: writing start"
		A "echo start > $RROOT/$RP/state && echo ok" >/dev/null
		while [ "$k" -lt 15 ]; do
			ms=$(modem_line | awk '{print $NF}'); [ "$ms" = running ] && break
			k=$((k+1)); sleep "$POLL"
		done
		[ "$ms" = running ] || bad "ALERT modem is DOWN (state '${ms:-?}') after writing start: reboot the phone"
	fi
	if [ "$ms" = running ]; then
		[ -z "$FLAG" ] || A "rm -f $FLAG"
		data_recheck
	fi
	if [ "$(A 'echo 0 > /sys/module/ipa/parameters/ssr_debug && echo ok')" = ok ]; then say "INFO  restored: ssr_debug=0"
	else say "WARN  could not write ssr_debug=0 (adbd not root after a reset?): a reboot clears it"; fi
	if [ "$WIFION" = 1 ]; then say "INFO  Wi-Fi left as it was (--wifi-on)"
	else
		if [ "$WIFI0" = 1 ]; then A 'svc wifi enable'; fi
		say "INFO  Wi-Fi back on if it was on (was ${WIFI0:-?})"
	fi
}
on_exit() { restore; }
on_sig() { restore; exit "$((128+$1))"; }

# lines after this run's marker (nothing when the marker is missing)
after_marker() { awk -v m="$MARK" 'f{print} index($0,m){f=1}' ; }
# both restart lines for the modem, in order
restart_proven() { awk -v n="$1" 'index($0,"stopped remote processor") && index($0,n){s=1; next} s && index($0,"is now up") && index($0,n){ok=1} END{exit ok?0:1}'; }

# INFO lines for a restart with a SIM in (#328, MODEM.md "SSR with a SIM
# present"): SIM state, the radio daemon's re-attach, rmnet and the data
# gate. Verdicts stay with the checks above; these only give the reader
# what to look at. Prints nothing without a SIM. Never changes anything.
sim_info() {
	local before=$1 sop=$2 k=0 st lg kill sw dc
	if [ -z "$before" ] || no_sim_present "$before"; then return 0; fi
	while :; do
		st=$(A getprop gsm.sim.state)
		[ "$st" = "$before" ] && break
		[ "$k" -ge "$TIMEOUT" ] && break
		k=$((k+1)); sleep "$POLL"
	done
	if [ "$st" = "$before" ]; then say "INFO  SIM state back as before: '$st' (SIM re-read after the restart)"
	else say "INFO  SIM state '${st:-?}' (was '$before') ${TIMEOUT}s after the restart: ABSENT here means the modem or the radio daemon did not re-read the SIM (MODEM.md, SSR with a SIM present)"; fi
	lg=$(A "logcat -d 2>/dev/null | grep -E 'modem services gone|attached to the modem|setupDataCall refused' | tail -6")
	if [ -n "$lg" ]; then say "INFO  radio-hal-open log (last): $(printf '%s' "$lg" | tr '\n' '|')"
	else say "INFO  radio-hal-open log: no 'modem services gone' / 'attached to the modem' line in logcat (buffer wrapped, or not logged)"; fi
	kill=$(A getprop persist.vendor.radio.open.data); sw=$(A settings get global mobile_data)
	dc=$(data_counts) || dc="? ?"
	say "INFO  data policy: kill switch persist.vendor.radio.open.data='${kill:-unset}', Android mobile_data='${sw:-?}' (not trustworthy on 24.0), SIM '${sop:-?}', MOBILE entries=${dc% *}, rmnet_data addresses=${dc#* }"
	if [ "${dc% *}" != 0 ] || [ "${dc#* }" != 0 ]; then
		if printf '%s' "$sop" | grep -qi datasim; then say "INFO  data is up with the free-data SIM in: allowed only if the switch was on before the run (it was off, so this is unexpected)"
		else say "INFO  data is up and the SIM is not the free-data one: must not happen (the FAIL from the data re-check names it)"; fi
	fi
}

go_main() {
	PF_GO=1; preflight
	[ "$fails" -eq 0 ] || { say "REFUSED  preflight failed ($fails)"; return 2; }
	local m up0 svc0 rad0 sub0 sub1 up1 i st n out after sr tr proof dn tout nm
	adbt root >/dev/null 2>&1; timeout -k 2 "$WAITT" "$ADB" wait-for-device >/dev/null 2>&1
	# state can change while adb restarts as root: check again right before the trigger
	fails=0; PF_GO=1; preflight
	[ "$fails" -eq 0 ] || { say "REFUSED  second preflight (after adb root) failed ($fails): state changed"; return 2; }
	m=$(modem_line); RP=${m%% *}; nm=$(printf '%s' "$m" | awk '{print $2}')
	svc0=$(svc_state); rad0=$(radio_state); sub0=$(data_sub); up0=$(A cat /proc/uptime | cut -d. -f1)
	# rmnet_data only exists with a SIM and data service: note it before the trigger
	rn0=$(rmnet_up); sst0=$(A getprop gsm.sim.state)
	say "INFO  interfaces before the trigger: $(net_list); rmnet_data count ${rn0:-0}; gsm.sim.state '${sst0:-?}'"
	# a run that failed leaves this behind; as the "before" state it would let a rerun pass
	case $rad0 in *=2*) say "REFUSED  the radio is already unavailable before the restart (${rad0% }): reboot first (#1029)"; return 2 ;; esac
	case $sub0:$sst0 in defaultDataSubId=-1:*LOADED*) say "REFUSED  a SIM is loaded but Android has no default data SIM before the restart: reboot first (#1029)"; return 2 ;; esac
	WIFI0=$(A 'settings get global wifi_on')
	if [ "$WIFION" = 1 ] || [ "$RACE" = 1 ]; then
		if [ "$WIFI0" != 1 ] || ! wifi_connected; then
			say "REFUSED  $([ "$RACE" = 1 ] && echo --wifi-race || echo --wifi-on): Wi-Fi is not on and connected before the trigger (wifi_on '${WIFI0:-?}'): nothing was stopped"; return 2; fi
		if [ "$RACE" = 1 ] && [ "$(A "[ -r $APCONF ] && echo conf-ok")" != conf-ok ]; then
			say "REFUSED  --wifi-race: $APCONF is not readable on the phone (push wifi-ap/wpa2.conf): without it a no-internet test AP cannot be rejoined after Wi-Fi off/on; nothing was stopped"; return 2; fi
		if [ "$RACE" = 1 ]; then say "INFO  --wifi-race: Wi-Fi is on and connected; it is turned off, then on again right after the modem is up"
		else say "INFO  --wifi-on: Wi-Fi is on and connected; it stays on for the restart"; fi
	fi
	ID=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
	MARK="ssr-check: trigger $ID"
	FLAG="$FLAGDIR/ssr-check-$ID.flag"
	trap 'on_exit' EXIT; trap 'on_sig 2' INT; trap 'on_sig 15' TERM; trap 'on_sig 1' HUP
	ARMED=1
	# phone-side guard BEFORE stop: if adb is lost it still starts the modem
	local gs gout
	gs="echo \$\$ > $FLAG; i=0; while [ -e $FLAG ] && [ \$i -lt $GUARD_S ]; do sleep 1; i=\$((i+1)); done; if [ -e $FLAG ]; then s=\$(cat $RROOT/$RP/state 2>/dev/null); [ \"\$s\" = running ] || echo start > $RROOT/$RP/state; rm -f $FLAG; fi"
	gout=$(A "echo $ID > $FLAG && (setsid nohup sh -c '$gs' </dev/null >/dev/null 2>&1 &); sleep 1; p=\$(cat $FLAG); [ -n \"\$p\" ] && [ \"\$p\" != $ID ] && kill -0 \$p && echo guard-ok")
	if [ "$gout" != guard-ok ]; then say "REFUSED  phone-side guard did not start (no flag/process): nothing was stopped"; return 2; fi
	say "INFO  phone-side guard running (writes start after ${GUARD_S}s if $FLAG still exists and the modem is not running)"
	if [ "$WIFION" = 1 ]; then
		say "INFO  trigger $ID: Wi-Fi left on, ssr_debug=1, echo stop; echo start > $RROOT/$RP/state"
	else
		say "INFO  trigger $ID: Wi-Fi off (was ${WIFI0:-?}), ssr_debug=1, echo stop; echo start > $RROOT/$RP/state"
		A 'svc wifi disable'
	fi
	if [ "$RACE" = 1 ]; then
		# no ath10k_stop() may overlap the trigger: wpa_supplicant gone for >= 5 s
		local w0=$SECONDS wmax=${SSR_WPA_T:-30}
		case $wmax in ''|*[!0-9]*) wmax=30 ;; esac
		[ "$wmax" -ge 6 ] || wmax=6
		while :; do
			if [ -z "$(A pidof wpa_supplicant)" ] && [ $((SECONDS-w0)) -ge 5 ]; then break; fi
			if [ $((SECONDS-w0)) -ge "$wmax" ]; then
				say "REFUSED  --wifi-race: wpa_supplicant still running ${wmax}s after svc wifi disable: nothing was stopped"; return 2; fi
			sleep 1
		done
		say "INFO  --wifi-race: wpa_supplicant gone for $((SECONDS-w0)) s, Wi-Fi settled"
	fi
	A 'echo 1 > /sys/module/ipa/parameters/ssr_debug'
	tout=$(A "echo '$MARK' > /dev/kmsg; echo stop > $RROOT/$RP/state; echo stop-rc=\$?; echo start > $RROOT/$RP/state; echo start-rc=\$?")
	sr=$(printf '%s\n' "$tout" | sed -n 's/^stop-rc=//p' | head -1); tr=$(printf '%s\n' "$tout" | sed -n 's/^start-rc=//p' | head -1)
	end=$((SECONDS+TIMEOUT))
	if [ "$RACE" = 1 ]; then
		# svc wifi enable right after "is now up" (FW_READY follows ~4 s later)
		local rend=$((SECONDS+20)) rp=${SSR_RACE_POLL:-0.1} up=0
		printf '%s' "$rp" | grep -qE '^[0-9]+(\.[0-9]+)?$' || rp=0.1
		while :; do
			A dmesg | after_marker | awk -v n="$nm" 'index($0,"is now up") && index($0,n){f=1} END{exit f?0:1}' && { up=1; break; }
			[ "$SECONDS" -ge "$rend" ] && break
			sleep "$rp"
		done
		if [ "$up" = 1 ]; then A 'svc wifi enable'; RACE_EN=1; say "INFO  --wifi-race: svc wifi enable sent right after 'remote processor $nm is now up'"
		else bad "--wifi-race: no 'remote processor $nm is now up' within 20 s: svc wifi enable not sent by the race (restore sends it)"; fi
	fi
	if [ -z "$sr" ] || [ -z "$tr" ]; then say "WARN  trigger output incomplete (adb lost during the restart?): '$(printf '%s' "$tout" | tr '\n' ' ')'"; fi
	if [ -n "$sr" ] && [ "$sr" != 0 ]; then bad "echo stop > $RROOT/$RP/state failed (rc=$sr): the modem was not restarted"; end=$SECONDS; fi
	if [ -n "$tr" ] && [ "$tr" != 0 ]; then bad "echo start > $RROOT/$RP/state failed (rc=$tr)"; end=$SECONDS; fi
	# post-check
	st=; out=; proof=0
	while :; do
		if adb_up; then
			st=$(modem_line | awk '{print $NF}')
			out=$(A dmesg)
			after=$(printf '%s\n' "$out" | after_marker)
			[ "$st" = running ] && printf '%s\n' "$after" | restart_proven "$nm" && { proof=1; break; }
		fi
		[ "$SECONDS" -ge "$end" ] && break
		sleep "$POLL"
	done
	up1=$(A cat /proc/uptime | cut -d. -f1)
	if [ -z "$up1" ]; then bad "adb gone after the trigger within ${TIMEOUT}s: the SoC reset (#328 signature). After it boots read pstore: adb shell cat /sys/fs/pstore/console-ramoops-0, and ro.boot.powerup_reason"
		return 1; fi
	if [ "$up1" -lt "$up0" ]; then bad "uptime went back ($up0 -> $up1): the phone rebooted (#328). Read pstore now"; return 1; else ok "no reset (uptime $up0 -> $up1)"; fi
	out=$(A dmesg); after=$(printf '%s\n' "$out" | after_marker)
	if [ -z "$out" ]; then inconc "dmesg is empty or unreadable (no root?): the restart cannot be shown"
	elif ! printf '%s\n' "$out" | grep -qF -- "$MARK"; then inconc "marker '$MARK' not in dmesg (ring buffer wrapped or kmsg write failed): the restart cannot be shown"
	elif printf '%s\n' "$after" | restart_proven "$nm"; then ok "restart proven by dmesg after the marker: 'stopped remote processor $nm' then 'is now up'"
	else bad "restart NOT proven: no 'stopped remote processor $nm' followed by 'remote processor $nm is now up' after the marker (the modem may never have stopped)"; fi
	if [ "$st" = running ]; then ok "modem remoteproc running again"; else bad "modem remoteproc not running within ${TIMEOUT}s (state '${st:-?}')"; fi
	n=$(rmnet_up)
	say "INFO  interfaces after the restart: $(net_list); rmnet_data count ${n:-0}"
	if [ "${rn0:-0}" -le 0 ]; then say "INFO  rmnet: not checked (not up before trigger, SIM ${sst0:-?})"
	elif [ "${n:-0}" -gt 0 ]; then ok "rmnet_data interfaces back ($n)"; else bad "no rmnet_data interface after ${TIMEOUT}s (was up before: $rn0)"; fi
	if [ -n "$(A pidof radio-hal-open)" ]; then ok "radio-hal-open running"; else bad "radio-hal-open not running"; fi
	# #1029: the modem came back but its radio stayed off, seen without a SIM
	# too. Right after the restart Android can still show the old state, so it
	# has to read the same twice, RADIO_S apart.
	# One deadline for the radio, service state and data SIM waits together.
	local rad1='' rad2='' rend=$((SECONDS+TIMEOUT))
	while :; do
		rad1=$(radio_state); sleep "$RADIO_S"; rad2=$(radio_state)
		if [ -n "$rad2" ] && [ "$rad1" = "$rad2" ] && [ "$rad2" = "$rad0" ]; then break; fi
		[ "$SECONDS" -ge "$rend" ] && break
		sleep "$POLL"
	done
	if [ -z "$rad0" ] || [ -z "$rad2" ]; then inconc "radio power state unreadable (before '${rad0:-?}', after '${rad2:-?}')"
	elif [ "$rad1" = "$rad2" ] && [ "$rad2" = "$rad0" ]; then ok "radio power state as before ($rad2; 0 off, 1 on, 2 unavailable)"
	else bad "radio power state '$rad2' (was '$rad0') ${TIMEOUT}s after the restart: 0 off, 1 on, 2 unavailable; no reception (#1029)"; fi
	sim_info "$sst0" "$(A getprop gsm.sim.operator.alpha)"
	if [ "$WIFION" = 1 ] || [ "$RACE" = 1 ]; then
		local wl; wl=$([ "$RACE" = 1 ] && echo --wifi-race || echo --wifi-on)
		wend=$((SECONDS+TIMEOUT))
		# Android does not rejoin a saved network by itself when it failed
		# validation (the test AP has no internet): WifiClientModeImpl logs
		# NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN and the config's autojoin
		# stays off across Wi-Fi off/on (#328, p1230). Give Android SSR_JOIN_S s,
		# then join with `cmd wifi connect-network` from the test AP config on
		# the phone (the passphrase never goes through the host).
		local jend=$((SECONDS+JOIN_S)) joined=
		until wifi_connected || [ "$SECONDS" -ge "$jend" ] || [ "$SECONDS" -ge "$wend" ]; do sleep "$POLL"; done
		if ! wifi_connected && [ "$SECONDS" -lt "$wend" ]; then
			# strip CR, trailing blanks and one pair of surrounding double quotes
			local cl="tr -d '\\r' | sed 's/[ \\t]*\$//; s/^\"\\(.*\\)\"\$/\\1/'"
			joined=$(A "c=$APCONF; [ -r \$c ] || { echo noconf; exit 0; }; s=\$(sed -n 's/^ssid=//p' \$c | head -1 | $cl); p=\$(sed -n 's/^wpa_passphrase=//p' \$c | head -1 | $cl); [ -n \"\$s\" ] && [ -n \"\$p\" ] || { echo noconf; exit 0; }; if cmd wifi connect-network \"\$s\" wpa2 \"\$p\" >/dev/null 2>&1; then echo joined; else echo failed; fi")
			case $joined in
			joined) say "INFO  no auto-join within ${JOIN_S}s: a no-internet saved network has autojoin off after its first failed validation (not a Wi-Fi bug); joined with cmd wifi connect-network from $APCONF" ;;
			failed) say "INFO  no auto-join within ${JOIN_S}s; $APCONF is readable but cmd wifi connect-network failed: cannot tell autojoin-off from a Wi-Fi fault" ;;
			*) say "INFO  no auto-join within ${JOIN_S}s and no usable ssid/wpa_passphrase in $APCONF on the phone (push wifi-ap/wpa2.conf): cannot tell autojoin-off from a Wi-Fi fault" ;;
			esac
		fi
		until wifi_connected || [ "$SECONDS" -ge "$wend" ]; do sleep "$POLL"; done
		if wifi_connected; then ok "Wi-Fi connected again after the restart ($wl)"
		else bad "Wi-Fi did not reconnect within ${TIMEOUT}s after the restart ($wl$([ "$RACE" = 1 ] || echo "; 0243's recovery path"))"; fi
	fi
	if [ "$RACE" = 1 ]; then
		out=$(A dmesg); after=$(printf '%s\n' "$out" | after_marker)
		if printf '%s\n' "$after" | grep -qF 'config request rejected'; then bad "'config request rejected' in dmesg after the marker: the race hit the unfixed path (error 90)"
		else ok "no 'config request rejected'"; fi
		if ! printf '%s\n' "$after" | grep -qF 'waiting for firmware ready'; then
			inconc "race not hit: no 'waiting for firmware ready' (0243's wait) after the marker: Wi-Fi came up after FW_READY or the kernel lacks 0243; run again"
		elif printf '%s\n' "$after" | awk 'index($0,"waiting for firmware ready"){w=1; next} w && index($0,"device started after it"){ok=1} END{exit ok?0:1}'; then
			ok "0243 path proven: 'waiting for firmware ready', then 'device started after it'"
		else bad "'waiting for firmware ready' not followed by 'device started after it' (0243's wait ran, but the device did not start after it)"; fi
	fi
	# registration takes a few seconds once the radio is on
	local svc1
	until svc1=$(svc_state); [ "$svc1" = "$svc0" ] || [ "$SECONDS" -ge "$rend" ]; do sleep "$POLL"; done
	if [ "$svc1" = "$svc0" ]; then ok "service state as before (${svc1:-none})"; else bad "service state changed: '$svc0' -> '$svc1' (may need more time: re-run check)"; fi
	# #1029: if the SIM loads while the radio is unavailable, Android drops the
	# default data SIM for good, and `svc data enable` does nothing any more
	until sub1=$(data_sub); [ "$sub1" = "$sub0" ] || [ "$SECONDS" -ge "$rend" ]; do sleep "$POLL"; done
	if [ -z "$sub0" ] || [ -z "$sub1" ]; then inconc "default data SIM unreadable (before '${sub0:-?}', after '${sub1:-?}')"
	elif [ "$sub1" = "$sub0" ]; then ok "default data SIM as before ($sub1)"
	else bad "default data SIM '$sub1' (was '$sub0'): mobile data can't be turned on (#1029)"; fi
	# read again: the modem can crash during the waits above
	out=$(A dmesg | after_marker); [ -z "$out" ] || after=$out
	st=$(modem_line | awk '{print $NF}')
	[ "$st" = running ] || bad "modem remoteproc not running at the end of the checks (state '${st:-?}')"
	say "---- dmesg after the trigger (IPA/modem/rproc) ----"
	printf '%s\n' "$after" | grep -iE 'ipa|modem|rproc|remoteproc|ssr' | tail -40
	say "---- end ----"
	if printf '%s\n' "$after" | grep -iE 'kernel panic|watchdog bite|fatal error|crash|clock query: off' | grep -q .; then
		bad "crash/IPA-off marker in dmesg: $(printf '%s\n' "$after" | grep -iE 'kernel panic|watchdog bite|fatal error|crash|clock query: off' | head -3 | tr '\n' '|')"
	elif [ -n "$after" ]; then ok "no crash marker in dmesg"; fi
	if printf '%s\n' "$after" | grep -iE 'ipa|modem|rproc' | grep -iE 'error|fail|timeout|timed out' | grep -q .; then
		bad "IPA/modem/rproc error lines in dmesg (listed above)"; elif [ -n "$after" ]; then ok "no IPA/modem/rproc error line"; fi
	return 0
}

go() {
	local rc res
	go_main; rc=$?
	if [ "$ARMED" -eq 1 ]; then
		restore
		[ "$fails" -eq 0 ] || { [ "$rc" -eq 2 ] || rc=1; }
		[ "$rc" -ne 0 ] || [ "$INCONC" -eq 0 ] || rc=3
	fi
	case $rc in 0) res=PASS ;; 1) res=FAIL ;; 3) res=INCONCLUSIVE ;; *) res=REFUSED ;; esac
	say "RESULT  $res (rc=$rc)"
	return "$rc"
}

selftest() {
	local T pass=0 total=0 here
	here=$HERE
	T=$(mktemp -d); trap 'rm -rf "$T"' RETURN
	cat > "$T/adb" <<'X'
#!/bin/bash
# fake adb: answers from files in $FX; the trigger switches to the *.after files
# (and *.started after a start write, *.disabled after svc data disable)
f() { local n=$1 s
	for s in disabled started after; do
		case $s in disabled) [ -e "$FX/data_disabled" ] ;; started) [ -e "$FX/start_written" ] ;; after) [ -e "$FX/triggered" ] ;; esac \
			&& [ -e "$FX/$n.$s" ] && { cat "$FX/$n.$s"; return; }
	done
	if [ -e "$FX/rooted" ] && [ -e "$FX/$n.root" ]; then cat "$FX/$n.root"; else cat "$FX/$n" 2>/dev/null; fi; }
case $1 in
root) touch "$FX/rooted"; exit 0 ;;
wait-for-device) exit 0 ;;
get-state) [ -e "$FX/gone" ] && [ -e "$FX/triggered" ] && exit 1; echo device; exit 0 ;;
shell) shift; c="$*"
	[ -e "$FX/gone" ] && [ -e "$FX/triggered" ] && exit 1
	echo "$c" >> "$FX/log"
	case $c in
	*"echo stop >"*) mid=$(printf '%s' "$c" | grep -o 'ssr-check: trigger [0-9a-f]*'); echo "$mid" > "$FX/marker_id"
		echo "$c" > "$FX/triggered"; [ -e "$FX/hang" ] && sleep 4
		echo "stop-rc=$(cat "$FX/stoprc" 2>/dev/null || echo 0)"; echo "start-rc=$(cat "$FX/startrc" 2>/dev/null || echo 0)" ;;
	*guard-ok*) [ -e "$FX/noguard" ] || sh -c "$c" ;;
	"rm -f "*) sh -c "$c" ;;
	*"echo start >"*) echo x >> "$FX/start_written"; echo ok ;;
	*"ssr_debug 2>/dev/null"*) f marker ;;
	*"echo 1 >"*ssr_debug*) echo 1 > "$FX/ssr_debug_set" ;;
	*"echo 0 >"*ssr_debug*) echo 0 > "$FX/ssr_debug_cleared"; echo ok ;;
	"settings get global wifi_on") f wifi ;;
	*"echo conf-ok"*) [ -e "$FX/noconf" ] || echo conf-ok ;;
	*"/data/local/tmp/wpa2.conf"*) [ -e "$FX/noconf" ] && { echo noconf; exit 0; }; if [ -e "$FX/apconf" ]; then echo 'ni{WIFI[] CONNECTED}' > "$FX/conn.after"; touch "$FX/joined"; echo joined; else echo failed; fi ;;
	"svc wifi enable") echo wifi > "$FX/wifi_enabled" ;;
	"svc wifi disable") echo wifi > "$FX/wifi_off" ;;
	"svc data disable") echo x > "$FX/data_disabled" ;;
	*logcat*) f logcat ;;
	"getprop persist.vendor.radio.open.data") f killsw ;;
	"settings get global mobile_data") f mobdata ;;
	*runtime_status*) f ipa ;;
	*"remoteproc*"*) f rproc ;;
	*mCallState*) f call ;;
	*mServiceState*) f svc ;;
	*mRadioPowerState*) f radio ;;
	*defaultDataSubId*) [ -e "$FX/triggered" ] && touch "$FX/sub_read"; f sub ;;
	"dumpsys connectivity") f conn ;;
	"ip addr") f ipaddr ;;
	*"/sys/class/net"*) f nets ;;
	"pidof radio-hal-open") f pid ;;
	"pidof wpa_supplicant") f wpa ;;
	"cat /proc/uptime") f uptime ;;
	"id -u") echo 0 ;;
	"getprop gsm.sim.operator.alpha") f sim ;;
	"getprop gsm.sim.state") f simstate ;;
	dmesg) [ -e "$FX/late_crash" ] && [ -e "$FX/sub_read" ] && echo x > "$FX/crashed"; { f dmesg; [ -e "$FX/crashed" ] && echo '[ 30.0] remoteproc remoteproc0: crash detected in modem: type fatal error'; } | sed "s|MARKER|$(cat "$FX/marker_id" 2>/dev/null)|" ;;
	true) echo ok ;;
	esac ;;
esac
exit 0
X
	chmod +x "$T/adb"
	mkfix() { # dir for one case: happy path baseline
		local d=$1; mkdir -p "$d" "$d/ph/rproc/remoteproc0"
		echo present > "$d/marker"; echo active > "$d/ipa"
		echo "remoteproc0 4080000.remoteproc running" > "$d/rproc"
		printf '  mCallState=0\n  mCallState=0\n' > "$d/call"
		echo "mServiceState=voice mVoiceRegState=0(IN_SERVICE)" > "$d/svc"
		echo "    mRadioPowerState=1" > "$d/radio"
		echo "defaultDataSubId=1" > "$d/sub"
		echo "NetworkAgentInfo{ ni{MOBILE[LTE] DISCONNECTED}" > "$d/conn"
		printf '1: lo: <UP>\n    inet 127.0.0.1/8 scope host lo\n2: rmnet_data0: <UP>\n    inet6 fe80::1/64 scope link\n' > "$d/ipaddr"
		printf 'lo\nrmnet_data0\nwlan0\n' > "$d/nets"
		echo 1234 > "$d/pid"; echo "500.00 400.00" > "$d/uptime"; echo DataSIM > "$d/sim"; echo READY > "$d/simstate"; echo 1 > "$d/wifi"
		echo "[ 1.0] earlier line" > "$d/dmesg"
		# after the trigger
		echo "remoteproc0 4080000.remoteproc running" > "$d/rproc.after"
		echo "600.00 500.00" > "$d/uptime.after"
		printf '[ 9.0] ssr-check: trigger deadbeef0000\n[ 9.01] remoteproc remoteproc0: stopped remote processor 4080000.remoteproc\n[ 9.02] remote processor 4080000.remoteproc is now up\n[ 9.5] MARKER\n[ 9.6] remoteproc remoteproc0: stopped remote processor 4080000.remoteproc\n[ 9.7] ipa 5840000.ipa: ssr-dbg clock query: on\n[ 9.9] remoteproc remoteproc0: remote processor 4080000.remoteproc is now up\n' > "$d/dmesg.after"
		echo "remoteproc0 4080000.remoteproc running" > "$d/rproc.started"
	}
	local env_common="SSR_ADB_T=3 SSR_POLL=0.2 SSR_TIMEOUT=2 SSR_GUARD_S=3 SSR_JOIN_S=1 SSR_RADIO_S=0.2"
	runx() { # dir mode: one script run, output in $d/out, rc in $d/rc
		local d=$1 mode=$2
		env FX=$d ADB="$T/adb" SSR_FLAGDIR=$d/ph SSR_RPROC_ROOT=$d/ph/rproc $env_common bash "$here/ssr-check.sh" "$mode" ${WOPT:-} > "$d/out" 2>&1; echo $? > "$d/rc"
	}
	run() { # name want(rc 0/1/2/3) grep-pattern setup-cmds...
		local name=$1 want=$2 pat=$3 d="$T/fx.$1" rc out; shift 3
		mkfix "$d"; ( cd "$d"; eval "$@" )
		runx "$d" "${MODE:-go}"; rc=$(cat "$d/rc"); out=$(cat "$d/out")
		total=$((total+1))
		if [ "$rc" -eq "$want" ] && printf '%s\n' "$out" | grep -qE "$pat" && { [ "$want" -ne 2 ] || [ ! -e "$d/triggered" ]; }; then pass=$((pass+1)); say "ok   $name (rc=$rc)"
		else say "FAIL $name: rc=$rc want $want, pattern '$pat'"; printf '%s\n' "$out" | tail -12; fi
	}
	chk() { total=$((total+1)); if eval "$2"; then pass=$((pass+1)); say "ok   $1"; else say "FAIL $1"; fi; }
	run no0222 2 '0222 missing' 'rm marker'
	run call 2 'call active' "printf 'mCallState=1\n' > call"
	run dataon 2 'mobile data ON' "echo 'ni{MOBILE[LTE] CONNECTED}' > conn"
	run rmnetaddr 2 'mobile data ON' "printf '2: rmnet_data1: <UP>\n    inet6 2001:db8::1/64\n' >> ipaddr"
	run modemdown 2 'modem remoteproc not running' "echo 'remoteproc0 4080000.remoteproc offline' > rproc"
	run happy 0 'restart proven by dmesg' ':'
	run happy_log 0 'clock query: on' ':'
	run modemstuck 1 'modem remoteproc not running within' "echo 'remoteproc0 4080000.remoteproc crashed' > rproc.after"
	run normnet 1 'no rmnet_data interface' "printf 'lo\nwlan0\n' > nets.after"
	run nosim_norm 0 'rmnet: not checked \(not up before trigger, SIM ABSENT' "printf 'lo\nwlan0\n' > nets; echo ABSENT,ABSENT > simstate; : > sim"
	run normnet_listed 1 'interfaces after the restart: lo wlan0 ' "printf 'lo\nwlan0\n' > nets.after"
	run ipaoff 1 'crash/IPA-off marker' "echo '[ 9.2] ipa: ssr-dbg clock query: off' >> dmesg.after"
	run radio_back 0 'radio power state as before' ':'
	run radio_unavail 1 'radio power state .mRadioPowerState=2 . .was .mRadioPowerState=1' "echo mRadioPowerState=2 > radio.after"
	run radio_off_before 0 'radio power state as before' "echo mRadioPowerState=0 > radio"
	run radio_unavail_before 2 'radio is already unavailable before' "echo mRadioPowerState=2 > radio"
	run sub_lost_before 2 'no default data SIM before' "echo defaultDataSubId=-1 > sub; echo LOADED > simstate"
	run late_crash 1 'crash/IPA-off marker' 'touch late_crash'
	run radio_unreadable 3 'radio power state unreadable' ": > radio"
	run sub_back 0 'default data SIM as before .defaultDataSubId=1' ':'
	run sub_lost 1 'default data SIM .defaultDataSubId=-1. .was .defaultDataSubId=1' "echo defaultDataSubId=-1 > sub.after"
	run sub_none_before 0 'default data SIM as before .defaultDataSubId=-1' "echo defaultDataSubId=-1 > sub"
	run svc_lost 1 'service state changed' "echo 'mServiceState=voice mVoiceRegState=1(OUT_OF_SERVICE)' > svc.after"
	run reset 1 'SoC reset|rebooted' 'touch gone'
	run othersim 2 'othersim in: refused' 'echo othersim > sim'
	run othersim_case 2 'othersim in: refused' 'echo OTHERSIM > sim'
	run changed_call 2 'second preflight' "printf 'mCallState=1\n' > call.root"
	run changed_data 2 'second preflight' "echo 'ni{MOBILE[LTE] CONNECTED}' > conn.root"
	chk changed_no_side_effects "[ ! -e $T/fx.changed_call/wifi_off ] && [ ! -e $T/fx.changed_data/ssr_debug_set ]"
	chk trap_restores_happy "[ -e $T/fx.happy/ssr_debug_cleared ] && [ -e $T/fx.happy/wifi_enabled ]"
	chk trap_restores_after_fail "[ -e $T/fx.ipaoff/ssr_debug_cleared ] && [ -e $T/fx.ipaoff/wifi_enabled ]"
	# --wifi-on (0243's Wi-Fi-on restart): Wi-Fi stays as it is, and must reconnect
	wc='echo "ni{WIFI[] CONNECTED}" >> conn'
	WOPT=--wifi-on run wifion_happy 0 'Wi-Fi connected again after the restart' "$wc; cp conn conn.after"
	chk wifion_leaves_wifi_alone "[ ! -e $T/fx.wifion_happy/wifi_off ] && [ ! -e $T/fx.wifion_happy/wifi_enabled ] && [ -e $T/fx.wifion_happy/triggered ]"
	chk default_still_wifi_off "[ -e $T/fx.happy/wifi_off ] && ! grep -q 'Wi-Fi connected again' $T/fx.happy/out"
	WOPT=--wifi-on run wifion_noreconnect 1 'Wi-Fi did not reconnect' "$wc; echo 'ni{WIFI[] DISCONNECTED}' > conn.after"
	chk wifion_noreconnect_restored_nothing "[ ! -e $T/fx.wifion_noreconnect/wifi_off ] && [ ! -e $T/fx.wifion_noreconnect/wifi_enabled ]"
	WOPT=--wifi-on run wifion_wifi_off 2 'Wi-Fi is not on and connected' "$wc; echo 0 > wifi"
	WOPT=--wifi-on run wifion_not_connected 2 'Wi-Fi is not on and connected' ':'
	chk wifion_refused_nothing_stopped "[ ! -e $T/fx.wifion_not_connected/ssr_debug_set ] && [ ! -e $T/fx.wifion_not_connected/wifi_off ]"
	# --wifi-race (patch 0243's wait): Wi-Fi off, wpa_supplicant gone, enable right after "is now up"
	rc_='[ 9.95] ath10k_snoc: waiting for firmware ready after modem restart\n[ 13.9] ath10k_snoc: firmware ready, device started after it: recovery not needed\n'
	WOPT=--wifi-race run race_happy 0 "0243 path proven" "$wc; cp conn conn.after; printf '$rc_' >> dmesg.after"
	chk race_order_and_wifi "[ -e $T/fx.race_happy/wifi_off ] && [ -e $T/fx.race_happy/wifi_enabled ] && [ \$(grep -n 'svc wifi disable' $T/fx.race_happy/log | head -1 | cut -d: -f1) -lt \$(grep -n 'echo stop >' $T/fx.race_happy/log | head -1 | cut -d: -f1) ] && [ \$(grep -n 'svc wifi enable' $T/fx.race_happy/log | head -1 | cut -d: -f1) -gt \$(grep -n 'echo stop >' $T/fx.race_happy/log | head -1 | cut -d: -f1) ] && grep -q 'pidof wpa_supplicant' $T/fx.race_happy/log && grep -q 'Wi-Fi connected again after the restart (--wifi-race)' $T/fx.race_happy/out"
	WOPT=--wifi-race run race_nowait 3 'race not hit' "$wc; cp conn conn.after"
	chk race_nowait_not_fail "grep -q 'RESULT  INCONCLUSIVE' $T/fx.race_nowait/out && ! grep -q '^FAIL' $T/fx.race_nowait/out"
	WOPT=--wifi-race run race_rejected 1 'config request rejected' "$wc; cp conn conn.after; printf '$rc_[ 13.0] ath10k_snoc: config request rejected, error 90\n' >> dmesg.after"
	WOPT=--wifi-race run race_nostart 1 'not followed by .device started after it' "$wc; cp conn conn.after; printf '[ 9.95] ath10k_snoc: waiting for firmware ready after modem restart\n' >> dmesg.after"
	WOPT=--wifi-race run race_noreconnect 1 'Wi-Fi did not reconnect' "$wc; echo 'ni{WIFI[] DISCONNECTED}' > conn.after; printf '$rc_' >> dmesg.after"
	WOPT=--wifi-race run race_autojoin_off 0 'joined with cmd wifi connect-network' "$wc; echo 'ni{WIFI[] DISCONNECTED}' > conn.after; touch apconf; printf '$rc_' >> dmesg.after"
	chk race_autojoin_off_joined "[ -e $T/fx.race_autojoin_off/joined ]"
	WOPT=--wifi-race run race_autojoin_failed 1 'readable but cmd wifi connect-network failed' "$wc; echo 'ni{WIFI[] DISCONNECTED}' > conn.after; printf '$rc_' >> dmesg.after"
	chk race_autojoin_failed_not_noconf "! grep -q 'no usable ssid' $T/fx.race_autojoin_failed/out"
	WOPT=--wifi-race run race_noconf_refused 2 'REFUSED  --wifi-race: /data/local/tmp/wpa2.conf is not readable.*push wifi-ap/wpa2.conf' "$wc; touch noconf"
	chk race_noconf_nothing_stopped "[ ! -e $T/fx.race_noconf_refused/ssr_debug_set ] && [ ! -e $T/fx.race_noconf_refused/wifi_off ]"
	chk race_happy_no_join "[ ! -e $T/fx.race_happy/joined ]"
	WOPT=--wifi-race run race_wifi_off 2 'REFUSED  --wifi-race: Wi-Fi is not on' ':'
	chk race_refused_nothing_stopped "[ ! -e $T/fx.race_wifi_off/ssr_debug_set ] && [ ! -e $T/fx.race_wifi_off/triggered ]"
	WOPT=--wifi-race SSR_WPA_T=6 run race_wpa_stays 2 'wpa_supplicant still running' "$wc; echo 777 > wpa"
	chk race_wpa_stays_nothing_stopped "[ ! -e $T/fx.race_wpa_stays/triggered ] && [ ! -e $T/fx.race_wpa_stays/ssr_debug_set ] && [ -e $T/fx.race_wpa_stays/wifi_enabled ]"
	chk race_not_in_default "! grep -q 'pidof wpa_supplicant' $T/fx.happy/log"
	run wifi_was_off 0 'no crash marker in dmesg' 'echo 0 > wifi'
	chk wifi_off_stays_off "[ -e $T/fx.wifi_was_off/ssr_debug_cleared ] && [ ! -e $T/fx.wifi_was_off/wifi_enabled ]"
	MODE=check run check_ro 0 'PASS  0222 present' ':'
	# check mode never triggers: run() already requires no trigger only for rc 2; verify directly
	chk check_ro_read_only "[ ! -e $T/fx.check_ro/triggered ]"
	# --- #328 review fixes (c18544) ---
	# 1 restart proof: failed stop/start, no lines, old-run lines, wrong order
	run stopfail 1 'echo stop .* failed \(rc=1\)' "echo 1 > stoprc; printf '[ 9.5] MARKER\n' > dmesg.after"
	run startfail 1 'echo start .* failed \(rc=1\)' "echo 1 > startrc"
	run noproof 1 'restart NOT proven' "printf '[ 9.5] MARKER\n[ 9.6] unrelated\n' > dmesg.after"
	run oldlines 1 'restart NOT proven' "printf '[ 9.0] ssr-check: trigger deadbeef0000\n[ 9.01] remoteproc remoteproc0: stopped remote processor 4080000.remoteproc\n[ 9.02] remote processor 4080000.remoteproc is now up\n[ 9.5] MARKER\n' > dmesg.after"
	run order 1 'restart NOT proven' "printf '[ 9.5] MARKER\n[ 9.6] remote processor 4080000.remoteproc is now up\n[ 9.7] remoteproc remoteproc0: stopped remote processor 4080000.remoteproc\n' > dmesg.after"
	run otherproc 1 'restart NOT proven' "printf '[ 9.5] MARKER\n[ 9.6] stopped remote processor 17300000.remoteproc\n[ 9.9] remote processor 17300000.remoteproc is now up\n' > dmesg.after"
	# 3 empty dmesg / missing marker: INCONCLUSIVE, never PASS
	run emptydmesg 3 'INCONCLUSIVE  dmesg is empty' ": > dmesg.after"
	run nomarker 3 'INCONCLUSIVE  marker' "printf '[ 9.6] stopped remote processor 4080000.remoteproc\n[ 9.9] remote processor 4080000.remoteproc is now up\n' > dmesg.after"
	chk inconclusive_not_pass "! grep -q '^PASS  restart proven' $T/fx.emptydmesg/out && grep -q 'RESULT  INCONCLUSIVE' $T/fx.emptydmesg/out"
	# 2 restore starts a stopped/crashed modem (host, no adb loss)
	chk modemstuck_start_written "[ -e $T/fx.modemstuck/start_written ] && ! ls $T/fx.modemstuck/ph/ssr-check-*.flag >/dev/null 2>&1"
	chk stopfail_no_start_in_restore "[ ! -e $T/fx.stopfail/start_written ]"
	chk happy_flag_removed "! ls $T/fx.happy/ph/ssr-check-*.flag >/dev/null 2>&1"
	chk guard_before_stop "[ \$(grep -n 'guard-ok' $T/fx.happy/log | head -1 | cut -d: -f1) -lt \$(grep -n 'echo stop >' $T/fx.happy/log | head -1 | cut -d: -f1) ]"
	# 32-bit phone shell (#256): a guard length that would wrap on the phone is refused
	for gv in 2147483648 99999999999 012 1x 0 2 99999999 3601; do
		g=$(env FX=$T/fx.happy ADB="$T/adb" SSR_FLAGDIR=$T/fx.happy/ph SSR_RPROC_ROOT=$T/fx.happy/ph/rproc SSR_ADB_T=3 SSR_POLL=0.2 SSR_TIMEOUT=2 SSR_GUARD_S=$gv bash "$here/ssr-check.sh" go 2>&1); grc=$?
		chk "guard_s_refused_$gv" "[ $grc -eq 2 ] && printf '%s' '$g' | grep -q 'REFUSED  SSR_GUARD_S'"
	done
	g=$(env FX=$T/fx.happy ADB="$T/adb" SSR_FLAGDIR=$T/fx.happy/ph SSR_RPROC_ROOT=$T/fx.happy/ph/rproc SSR_ADB_T=3 SSR_POLL=0.2 SSR_TIMEOUT=0123456789 SSR_GUARD_S=3 bash "$here/ssr-check.sh" go 2>&1); grc=$?
	chk guard_timeout_refused "[ $grc -eq 2 ] && printf '%s' '$g' | grep -q 'REFUSED  SSR_TIMEOUT'"
	g=$(env SSR_JOIN_S=08 ADB="$T/adb" bash "$here/ssr-check.sh" go --wifi-race 2>&1); grc=$?
	chk join_s_leading_zero_refused "[ $grc -eq 2 ] && printf '%s' '$g' | grep -q 'REFUSED  SSR_JOIN_S'"
	run noguard 2 'phone-side guard did not start' 'touch noguard'
	chk noguard_nothing_stopped "[ ! -e $T/fx.noguard/triggered ]"
	# 5 othersim guard with empty operator name
	# SIM-present INFO lines (#328, backlog 1049): quiet without a SIM, shown with one
	run siminfo_quiet 0 'RESULT  PASS' "echo ABSENT,ABSENT > simstate; : > sim"
	chk siminfo_quiet_none "! grep -q 'SIM state\\|data policy\\|radio-hal-open log' $T/fx.siminfo_quiet/out"
	run siminfo_back 0 'INFO  SIM state back as before: .READY.' "echo 1 > killsw; echo 0 > mobdata; echo '[I] modem services gone; waiting for them to come back' > logcat"
	chk siminfo_lines "grep -q 'data policy: kill switch persist.vendor.radio.open.data=.1., Android mobile_data=.0. (not trustworthy on 24.0), SIM .DataSIM.' $T/fx.siminfo_back/out && grep -q 'radio-hal-open log (last): .*modem services gone' $T/fx.siminfo_back/out"
	run siminfo_flip 0 "INFO  SIM state 'ABSENT,ABSENT' \\(was 'READY'\\)" "echo ABSENT,ABSENT > simstate.after"
	run siminfo_nolog 0 "INFO  radio-hal-open log: no 'modem services gone'" ':'
	run siminfo_dataup 1 'INFO  data is up with the free-data SIM' "echo 'ni{MOBILE[LTE] CONNECTED}' > conn.after"
	run sim_empty 2 'operator name is empty' ': > sim'
	run sim_empty_absent 0 'RESULT  PASS' ": > sim; echo ABSENT,ABSENT > simstate"
	run sim_empty_notready 0 'RESULT  PASS' ": > sim; echo NOT_READY > simstate"
	run sim_empty_mixed 2 'operator name is empty' ": > sim; echo ABSENT,READY > simstate"
	run sim_empty_nostate 2 'operator name is empty' ": > sim; : > simstate"
	# 6 data after the restart
	run data_after 1 'mobile data came ON after the restart' "echo 'ni{MOBILE[LTE] CONNECTED}' > conn.after"
	chk data_after_disabled "[ -e $T/fx.data_after/data_disabled ]"
	run data_after_v6 1 'mobile data came ON after the restart' "printf '2: rmnet_data0: <UP>\n    inet6 2001:db8::5/64 scope global\n' > ipaddr.after"
	run data_unknown_after 1 'unknown after the restart' ": > conn.after"
	chk happy_data_check "grep -q 'mobile data still off after the restart' $T/fx.happy/out && [ ! -e $T/fx.happy/data_disabled ]"
	# 4 a failed run doesn't block the next one
	rm -f "$T/fx.ipaoff/triggered" "$T/fx.ipaoff/dmesg.after"; cp "$T/fx.happy/dmesg.after" "$T/fx.ipaoff/"; runx "$T/fx.ipaoff" go
	chk rerun_after_fail "[ \$(cat $T/fx.ipaoff/rc) = 0 ]"
	# signals during the trigger: host trap starts the modem again
	sigcase() { # name signal want-rc
		local name=$1 sig=$2 want=$3 d="$T/fx.$1" pid i rc
		mkfix "$d"; touch "$d/hang"
		echo "remoteproc0 4080000.remoteproc offline" > "$d/rproc.after"
		env FX=$d ADB="$T/adb" SSR_FLAGDIR=$d/ph SSR_RPROC_ROOT=$d/ph/rproc $env_common bash "$here/ssr-check.sh" go > "$d/out" 2>&1 &
		pid=$!
		for i in $(seq 100); do [ -e "$d/triggered" ] && break; sleep 0.1; done
		kill -"$sig" "$pid"; wait "$pid"; rc=$?
		chk "sig_$sig rc" "[ $rc -eq $want ]"
		chk "sig_$sig modem started again" "[ -e $d/start_written ] && ! ls $d/ph/ssr-check-*.flag >/dev/null 2>&1 && [ -e $d/ssr_debug_cleared ]"
	}
	sigcase sigint INT 130; sigcase sigterm TERM 143; sigcase sighup HUP 129
	# adb loss: the host dies (kill -9) after `stop`; the phone-side guard writes start itself
	d="$T/fx.guardkill"; mkfix "$d"; touch "$d/hang"; : > "$d/ph/rproc/remoteproc0/state"
	env FX=$d ADB="$T/adb" SSR_FLAGDIR=$d/ph SSR_RPROC_ROOT=$d/ph/rproc $env_common bash "$here/ssr-check.sh" go > "$d/out" 2>&1 &
	pid=$!
	for i in $(seq 100); do [ -e "$d/triggered" ] && break; sleep 0.1; done
	chk guard_waits_while_flag_exists "[ ! -s $d/ph/rproc/remoteproc0/state ]"
	kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
	for i in $(seq 60); do [ -s "$d/ph/rproc/remoteproc0/state" ] && break; sleep 0.2; done
	chk guard_writes_start_without_host "[ \"\$(cat $d/ph/rproc/remoteproc0/state)\" = start ] && ! ls $d/ph/ssr-check-*.flag >/dev/null 2>&1"
	# adb loss after the modem is back up: the guard must not write start to a running modem
	d="$T/fx.guardup"; mkfix "$d"; touch "$d/hang"; : > "$d/ph/rproc/remoteproc0/state"
	env FX=$d ADB="$T/adb" SSR_FLAGDIR=$d/ph SSR_RPROC_ROOT=$d/ph/rproc $env_common bash "$here/ssr-check.sh" go > "$d/out" 2>&1 &
	pid=$!
	for i in $(seq 100); do [ -e "$d/triggered" ] && break; sleep 0.1; done
	kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
	echo running > "$d/ph/rproc/remoteproc0/state"
	for i in $(seq 60); do ls $d/ph/ssr-check-*.flag >/dev/null 2>&1 || break; sleep 0.2; done
	chk guard_skips_running_modem "[ \"\$(cat $d/ph/rproc/remoteproc0/state)\" = running ] && ! ls $d/ph/ssr-check-*.flag >/dev/null 2>&1"
	say "selftest: $pass/$total passed"
	[ "$pass" -eq "$total" ]
}

case $CMD in
check) preflight; [ "$fails" -eq 0 ] && say "preflight OK" || say "preflight FAILED ($fails)"; [ "$fails" -eq 0 ] ;;
go) go ;;
selftest) selftest ;;
*) say "usage: $0 [check|go [--wifi-on|--wifi-race]|selftest]"; exit 64 ;;
esac
