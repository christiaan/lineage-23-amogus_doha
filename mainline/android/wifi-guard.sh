# Sourced ON the phone by wifi-check.sh, wifi-connect-check.sh and
# wifi-key-check.sh (doha_android#87, review 809a): push it next to them.
# Gives the three scripts the same safety net:
#  - doha_int_default: a script started with `nohup ... &` has INT/HUP ignored,
#    so its trap would never run; re-exec with default signals (as host
#    scripts do through lib/doha-test.sh);
#  - doha_refuse_tcp: Wi-Fi off strands a phone that adb reaches over Wi-Fi;
#  - doha_wifi_arm/doha_wifi_restore: read Wi-Fi, SoftAP, stay-on and the saved
#    test networks first; the restore (EXIT/INT/TERM/HUP trap) puts them back,
#    and a second signal during it is ignored;
#  - doha_until: a bounded wait (count x interval), never an endless loop;
#  - doha_to: every `cmd wifi`, `dumpsys wifi` and `settings` call here runs under
#    toybox `timeout -k 2 N` (DOHA_WG_TMO, default 10 s): a hung framework call
#    can't hang the script or its restore. A timeout is never a pass.
#  - doha_wc: the same for the connect and key checks' own `cmd wifi` calls (rc 3).
# Verdict words: PASS/FAIL (rc 1) and INCONCLUSIVE (rc 3); rc 3 also for REFUSED.
# A restore that can't be read back prints NOT RESTORED and the exit status is 4,
# which outranks every other status (also a signal's). A phone-side outer `timeout`
# (test-boot.sh) returns 124 whatever the script did, so the host maps a NOT RESTORED
# line in the output to rc 4 itself.
# Shell arithmetic is 32-bit in mksh: docs/mainline/ANDROID-USERSPACE.md.
WG_ARMED=0; WG_DONE=0; WG_NETS=""; WG_TOUCH_STAY=0; WG_BAD=0
WG_TMO=${DOHA_WG_TMO:-10}
case $WG_TMO in ''|*[!0-9]*) WG_TMO=10 ;; esac

# doha_to CMD...: CMD bounded by toybox timeout (124 = timed out, 137 = had to be killed)
doha_to() { timeout -k 2 "$WG_TMO" "$@"; }
doha_hung() { [ "$1" = 124 ] || [ "$1" = 137 ]; }

# doha_wc ARGS...: `cmd wifi ARGS` bounded, for the connect and key checks. A timeout is never
# silent or a pass: it prints INCONCLUSIVE on stderr and leaves $T/hung, which the script
# turns into rc 3 at its end (doha_wc_hung); after the first hang the later calls are skipped
# (rc 124), so the waits end at once. Works inside pipelines and $( ): the marker is a file.
doha_wc() {
	local rc
	[ -e "$T/hung" ] && return 124
	doha_to cmd wifi "$@"; rc=$?
	doha_hung $rc && { echo "INCONCLUSIVE: cmd wifi $1 hung (> $WG_TMO s)" >&2; echo "$1" > "$T/hung"; }
	return $rc
}
doha_wc_hung() { [ -e "$T/hung" ]; }

# doha_early_trap: call right after setting $T and before creating it, so that a
# failure or signal before doha_wifi_arm (which installs the restoring traps)
# still removes it. 130/143/129 as the default signal exits.
doha_early_trap() {
	trap 'rm -rf "$T"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	trap 'exit 129' HUP
}

doha_int_default() {
	[ -z "${DOHA_INT_RESET:-}" ] || { unset DOHA_INT_RESET; return 0; }  # don't leak the marker
	local ig
	ig=$(awk '/^SigIgn/{print $2}' /proc/$$/status 2>/dev/null)
	case $ig in ''|*[!0-9a-fA-F]*) return 0 ;; esac   # unreadable: carry on
	ig=${ig#"${ig%?}"}   # last hex digit = signals 1-4 (HUP, INT): 4 bits, safe in 32-bit mksh
	[ $(( 0x$ig & 3 )) -ne 0 ] || return 0
	env --default-signal=INT true 2>/dev/null || return 0   # no such env: carry on
	DOHA_INT_RESET=1 exec env --default-signal=INT,HUP "$(readlink /proc/$$/exe)" "$0" "$@"
}

doha_wifi_state() { doha_to dumpsys wifi 2>/dev/null | grep -m1 -E '^Wi-Fi is ' | sed 's/^Wi-Fi is //'; }

# 0 = ok to go on; 1 = adb reaches the phone over Wi-Fi (adb tcpip, or Wireless
# debugging): refuse. Callers may pass the host's serial in DOHA_ADB_SERIAL.
# Phone side: the adb TCP and TLS port properties, the adb_wifi_enabled setting,
# and a non-loopback listener on 5555 or the TLS port in /proc/net/tcp*.
doha_refuse_tcp() {
	local p v f rc hp="" PN=${DOHA_PROC_NET:-/proc/net}
	for p in service.adb.tcp.port persist.adb.tcp.port service.adb.tls.port persist.adb.tls_port; do
		v=$(getprop $p 2>/dev/null)
		case $v in ''|0|-1) ;; *) echo "REFUSED: adb runs over TCP ($p=$v): turning Wi-Fi off would strand the phone"; return 1 ;; esac
		case $p:$v in *tls*:*[!0-9]*|*tls*:'') ;; *tls*:*) hp=$(printf '%04X' "$v") ;; esac
	done
	v=$(doha_to settings get global adb_wifi_enabled 2>/dev/null); rc=$?
	# a hung call or an empty answer is unknown, not "off": refuse (rc 1 here, INCONCLUSIVE rc 3 in the callers).
	# The setting exists on the phones checked (prints 0 when Wireless debugging is off).
	if doha_hung $rc || [ -z "$v" ] || [ "$v" = null ]; then
		echo "INCONCLUSIVE: can't read adb_wifi_enabled (settings get hung or printed nothing): can't tell whether Wireless debugging is on, not starting"; return 1
	fi
	[ "$v" != 1 ] || { echo "REFUSED: Wireless debugging is on (adb_wifi_enabled=1): turning Wi-Fi off would strand the phone"; return 1; }
	for f in $PN/tcp $PN/tcp6; do
		awk -v p2="$hp" '$4 == "0A" && $2 !~ /^(0100007F|00000000000000000000000001000000):/ {
			n = split($2, a, ":"); if (a[n] "" == "15B3" || (p2 != "" && a[n] "" == p2 "")) f = 1 }
			END { exit !f }' $f 2>/dev/null && { echo "REFUSED: adbd listens on 5555 or the Wireless debugging port ($f): turning Wi-Fi off would strand the phone"; return 1; }
	done
	case ${DOHA_ADB_SERIAL:-} in *:*|adb-*|*_adb-tls-connect*) echo "REFUSED: the adb serial is a TCP address or a Wireless debugging name: turning Wi-Fi off would strand the phone"; return 1 ;; esac
	return 0
}

# doha_until COUNT SECONDS CMD...: runs CMD up to COUNT times, SECONDS apart;
# 0 as soon as CMD succeeds, 1 when COUNT is used up.
doha_until() {
	local n=$1 s=$2 i=0; shift 2
	while ! "$@"; do
		i=$((i + 1)); [ $i -ge "$n" ] && return 1
		sleep $s
	done
	return 0
}

# doha_wifi_arm [NETWORK...]: records the state the restore returns to.
# 1 (and INCONCLUSIVE printed) when Wi-Fi can't be read: nothing to go back to.
doha_wifi_arm() {
	local n o rc
	WG_NETS=$*
	command -v timeout > /dev/null 2>&1 || { echo "INCONCLUSIVE: no timeout command on the phone: can't bound cmd wifi, not starting"; return 1; }
	command -v cmd > /dev/null 2>&1 || { echo "INCONCLUSIVE: no cmd on the phone (cmd wifi missing): not starting"; return 1; }
	o=$(doha_to cmd wifi status 2>&1); rc=$?
	doha_hung $rc && { echo "INCONCLUSIVE: cmd wifi status hung (> $WG_TMO s): not starting"; return 1; }
	case "$rc:$o" in 127:*|*"Can't find service"*|*"No shell command implementation"*) echo "INCONCLUSIVE: cmd wifi is not available on this phone: not starting"; return 1 ;; esac
	WG_WIFI=$(doha_wifi_state)
	[ -n "$WG_WIFI" ] || { echo "INCONCLUSIVE: Wi-Fi state unreadable (dumpsys wifi), can't restore it afterwards: not starting"; return 1; }
	iw dev 2>/dev/null | grep -q 'type AP' && WG_AP=1 || WG_AP=0
	WG_STAY=$(settings get global stay_on_while_plugged_in 2>/dev/null)
	WG_PRESAVED=" "
	for n in $WG_NETS; do
		o=$(doha_to cmd wifi list-networks 2>/dev/null); rc=$?
		doha_hung $rc && { echo "INCONCLUSIVE: cmd wifi list-networks hung (> $WG_TMO s): saved networks unknown, not starting"; return 1; }
		echo "$o" | grep -q "$n" && WG_PRESAVED="$WG_PRESAVED$n "
	done
	WG_ARMED=1
	trap 'doha_wifi_exit $?' EXIT
	trap 'doha_wifi_exit 130' INT
	trap 'doha_wifi_exit 143' TERM
	trap 'doha_wifi_exit 129' HUP
}

doha_wifi_exit() {
	local rc=$1
	trap '' INT TERM HUP   # a second signal doesn't interrupt the restore
	doha_wifi_restore
	[ $WG_BAD = 0 ] || rc=4   # NOT RESTORED outranks every other status
	exit $rc
}

wg_is() { [ "$(doha_wifi_state)" = "$1" ]; }
wg_bad() { echo "NOT RESTORED: $*"; WG_BAD=1; }

doha_wifi_restore() {
	local n id t rc o
	[ $WG_DONE = 0 ] || return 0
	WG_DONE=1
	if [ $WG_ARMED = 1 ]; then
		if [ $WG_AP = 0 ] && iw dev 2>/dev/null | grep -q 'type AP'; then
			doha_to cmd wifi stop-softap > /dev/null 2>&1; rc=$?
			! doha_hung $rc || wg_bad "cmd wifi stop-softap hung (> $WG_TMO s): the SoftAP may still be up"
		fi
		case $WG_WIFI in enabled|enabling) t=enabled ;; *) t=disabled ;; esac
		doha_to cmd wifi set-wifi-enabled $t > /dev/null 2>&1
		# read it back (bounded: 10 tries, 1 s apart): the framework takes a moment
		doha_until 10 1 wg_is $t || wg_bad "Wi-Fi is '$(doha_wifi_state)', should be $t (was '$WG_WIFI' at the start)"
		for n in $WG_NETS; do
			case "$WG_PRESAVED" in *" $n "*) ;; *)
				o=$(doha_to cmd wifi list-networks 2>/dev/null); rc=$?
				if doha_hung $rc; then wg_bad "cmd wifi list-networks hung (> $WG_TMO s): saved network $n may be left"; continue; fi
				id=$(echo "$o" | grep "$n" | awk '{print $1}')
				if [ -n "$id" ]; then
					doha_to cmd wifi forget-network $id > /dev/null 2>&1; rc=$?
					! doha_hung $rc || wg_bad "cmd wifi forget-network hung (> $WG_TMO s): saved network $n may be left"
				fi ;;
			esac
		done
		if [ $WG_TOUCH_STAY = 1 ]; then
			case $WG_STAY in ''|0|null) svc power stayon false > /dev/null 2>&1 ;; *) settings put global stay_on_while_plugged_in "$WG_STAY" > /dev/null 2>&1 ;; esac
		fi
	fi
	[ -z "${WG_CLEANUP:-}" ] || eval "$WG_CLEANUP"   # e.g. rm the private temp dir
	return 0
}
