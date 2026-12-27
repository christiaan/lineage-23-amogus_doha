#!/bin/bash
# GNSS fix check for the mainline Android image, driven from the host over
# adb (doha_android#231, docs/mainline/ANDROID-USERSPACE.md section 24).
# Written at the desk, NOT yet run on the phone. The dumpsys parsers match
# the Android 17 dump code (frameworks/base/services/core/java/com/android/
# server/location/: LocationProviderManager.dump, Location.toString,
# GnssLocationProvider.dump, GnssMetrics.dumpGnssMetricsAsText); only a real
# dump on the phone can confirm them, but the formats are no longer guesses.
#
# OWNER STEP: a fix needs sky view. Take the phone outside (a laptop on the
# cable, or `start`, unplug, walk, replug, `collect`). Cold start, no
# assistance data: the HAL README expects a first fix within minutes.
#
# Never touches mobile data (doha_android/CLAUDE.md: no data with the othersim
# SIM): no `svc data`, no `settings put global ...data...`, no XTRA
# injection (`force_xtra_injection` would download). Wi-Fi is left as is.
# PRIVACY: no coordinate is ever printed or saved. Everything read from
# dumpsys/logcat goes through redact(); only accuracy, age and counts show.
#
# Usage: gnss-fix-check.sh run      [--timeout S] [--app PKG] [--cold] [--yes] [--allow-permissive]
#        gnss-fix-check.sh start    [--app PKG] [--cold]     (prepare, then you go outside)
#        gnss-fix-check.sh collect  [--allow-permissive]     (one evaluation of what happened since start)
#        gnss-fix-check.sh selftest                          (canned output, no phone)
# Env: S=<adb serial> (default <test-unit>), TIMEOUT (default 600 s).
#
# The trigger. Android 17's `cmd location` has no "request updates" command
# (it has is-location-enabled, set-location-enabled, providers ... and
# set-automotive-gnss-suspended), and GnssLocationProvider only starts the
# HAL when a client asks for GPS updates. The image ships no app that does.
# So: --app PKG launches an installed GPS app with `monkey` (e.g. a GPS
# status app the owner sideloaded; it needs the location permission granted
# once, by hand: `pm grant PKG android.permission.ACCESS_FINE_LOCATION`).
# Without --app the script assumes a client is already requesting and says
# so: if the HAL never logs "start", the verdict is FAIL(no request).
#
# Verdict PASS needs all of: SELinux Enforcing (unless --allow-permissive),
# the HAL's "first fix N ms after start" line, a gps last-location from
# dumpsys with a plausible accuracy newer than the run's start, and 0
# denials for the GNSS domains during the run. Exit 1 on FAIL, 3 INCONCLUSIVE
# (no valid start baseline: a cached fix could not be told from a fresh one),
# 2 refused/usage.
#
# Phone state: the script turns location on and may launch --app. Both are
# undone on every exit (normal, error, INT/TERM/HUP; a second signal during
# the cleanup is ignored): the previous location mode is read first and put
# back, the launched app is force-stopped. Exception: a successful `start`
# leaves location on and the app running for the walk, and saves the previous
# mode and the app on the phone; `collect` restores them. A new start refuses
# while that state exists. If collect can never run, restore by hand:
#   adb shell cmd location set-location-enabled $(adb shell cat /data/local/tmp/gnss-prev-loc)
#   adb shell am force-stop $(adb shell cat /data/local/tmp/gnss-app)   # if one was saved
#   adb shell rm -f /data/local/tmp/gnss-baseline-up /data/local/tmp/gnss-prev-loc /data/local/tmp/gnss-app
# Fresh = gps fix whose et (boottime ms) is later than /proc/uptime read at
# start. Without --yes the script needs a terminal for the owner prompt.
set -u
S=${S:-TESTUNIT01}
TIMEOUT=${TIMEOUT:-600}
POLL=${GNSS_POLL:-10}
MODE=${1:-}; shift || true
APP=; COLD=0; YES=0; PERM=0
while [ $# -gt 0 ]; do
	case $1 in
	--timeout|--app) [ $# -ge 2 ] || { echo "$1 needs a value" >&2; exit 2; }
		if [ "$1" = --timeout ]; then TIMEOUT=$2; else APP=$2; fi; shift ;;
	--cold) COLD=1 ;;
	--yes) YES=1 ;;
	--allow-permissive) PERM=1 ;;
	*) echo "unknown option $1" >&2; exit 2 ;;
	esac
	shift
done
case $TIMEOUT in ''|*[!0-9]*|0) echo "TIMEOUT must be a positive integer (seconds), got '$TIMEOUT'" >&2; exit 2 ;; esac
case $POLL in ''|*[!0-9]*) echo "GNSS_POLL must be an integer" >&2; exit 2 ;; esac
# $APP is pasted into a phone shell string (quoted there too): a package name only.
if [ -n "$APP" ] && ! [[ $APP =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$ ]]; then
	echo "refusing --app '$APP': not a package name" >&2; exit 2
fi
# Shared helpers (serial refusal, redaction, PASS/FAIL tally): lib/doha-test.sh.
. "$(dirname "$0")/lib/doha-test.sh"
[ "$MODE" = selftest ] && doha_int_default "$MODE" "$@"
[ "$MODE" = selftest ] || doha_guard "$S" || exit 2   # same refusal text as every doha script
# A cmd...: adb shell under `timeout -k 2` ($AT s, default 60), CRs removed;
# returns 1 if adb itself failed (offline, timeout), else 0 (the phone
# command's own status is not reported).
A() { DOHA_S=$S AT=${AT:-60} doha_sh_out "$@"; }

# ---- phone state: restored on every exit --------------------------------------
LOC_CHANGED=0 PREV_LOC= APP_LAUNCHED=0 KEEP=0 CLEANED=0 OWN_STATE=0
STATE=/data/local/tmp
restore_phone() {
	local r=0
	if [ "$LOC_CHANGED" = 1 ] && [ -n "$PREV_LOC" ]; then
		AT=20 A cmd location set-location-enabled "$PREV_LOC" > /dev/null || r=1
		[ "$(AT=20 A cmd location is-location-enabled)" = "$PREV_LOC" ] || r=1
		[ $r = 0 ] && echo "location mode restored to $PREV_LOC" || echo "WARNING: could not restore location mode to $PREV_LOC (check the phone)" >&2
	fi
	if [ "$APP_LAUNCHED" = 1 ] && [ -n "$APP" ]; then
		AT=20 A "am force-stop '$APP'" > /dev/null || { echo "WARNING: could not force-stop $APP" >&2; r=1; }
	fi
	# only the state this run wrote (start/run) or took over (collect): never a
	# pending start's saved original mode
	[ "$OWN_STATE" = 1 ] && { AT=20 A "rm -f $STATE/gnss-baseline-up $STATE/gnss-prev-loc $STATE/gnss-app" > /dev/null || true; }
	return $r
}
# finish rc: the only way out once the traps are set. Further signals are
# ignored while the cleanup runs; it runs once.
finish() {
	trap '' INT TERM HUP
	kill $(jobs -p) 2> /dev/null
	if [ $CLEANED = 0 ]; then
		CLEANED=1
		[ $KEEP = 1 ] || restore_phone || { [ "$1" = 0 ] && set -- 1; }
	fi
	trap - EXIT
	exit "$1"
}
install_traps() {
	trap 'finish $?' EXIT
	trap 'finish 130' INT
	trap 'finish 143' TERM
	trap 'finish 129' HUP
}

# Remove every lat,lon pair, "lat=/lon=" field and MAC address from text.
redact() { doha_redact; }

# ---- parsers (stdin = dumpsys location, never printed raw) -----------------
# Real format (LocationProviderManager.dump + Location.toString), under the
# line "gps provider:" (a "gps provider [mock]:" block is skipped on purpose:
# a mock location must never count as a fix):
#   last location=Location[gps 52.000000,5.000000 hAcc=4.5 et=+1h2m3s400ms alt=1.0 vAcc=8.0 vel=0.0 {Bundle[{satellites=7, meanCn0=31, maxCn0=40}]}]
# et is elapsedRealtime (boottime, includes suspend, like /proc/uptime),
# printed by TimeUtils.formatDuration: "+1h2m3s400ms", "+5s", "0" for zero.
# There is no wall-clock time in it. With several running users the line
# sits under "user N:" (still matched). Prints "<hAcc> <et_seconds>" or
# nothing; the coordinates are matched but dropped.
parse_gps_fix() {
	awk '
	/^ *gps provider:/ { in_gps = 1; next }
	/^ *[a-z_]+ provider( \[mock\])?:/ { in_gps = 0 }
	in_gps && /last location=Location\[gps / {
		acc = ""; et = ""
		if (match($0, /hAcc=[0-9.]+/)) acc = substr($0, RSTART + 5, RLENGTH - 5)
		if (match($0, /et=\+?[0-9a-z]+/)) et = substr($0, RSTART + 3, RLENGTH - 3)
		s = 0; t = et; sub(/^\+/, "", t)
		while (match(t, /^[0-9]+(d|h|ms|m|s)/)) {
			tok = substr(t, 1, RLENGTH); t = substr(t, RLENGTH + 1)
			n = tok + 0
			if (tok ~ /ms$/) s += n / 1000
			else if (tok ~ /d$/) s += n * 86400
			else if (tok ~ /h$/) s += n * 3600
			else if (tok ~ /m$/) s += n * 60
			else s += n
		}
		print (acc == "" ? "?" : acc), s
		exit
	}'
}
# GnssMetrics text inside the gps provider block (GNSS_KPI_START ... END):
#   "  Number of CN0 reports: 12" / "  Top 4 Avg CN0 mean (dB-Hz): 31.5"
parse_cn0() { grep -E '^ *(Number of CN0 reports|Top 4 Avg CN0 mean)' | sed 's/^ *//' | redact | head -3; }
# Time to first fix, from the same block: "  TTFF mean (sec): 48.21" (printed only
# when "Number of TTFF reports" > 0; GnssLocationProvider logs it at the first
# fix after each start). Prints seconds or nothing.
parse_ttff_dump() { sed -n 's/^ *TTFF mean (sec): *\([0-9.]*\).*/\1/p' | head -1; }
# Satellites used in the last gps fix: the Location extras
# "{Bundle[{satellites=7, meanCn0=31, maxCn0=40}]}" (GnssLocationProvider sets
# "satellites" to the number used IN FIX, not visible). The visible count only
# exists in the HAL log ("first SV status"). Prints N or nothing.
parse_gps_sats_used() { awk '/^ *gps provider:/{g=1;next} /^ *[a-z_]+ provider( \[mock\])?:/{g=0} g && /last location=Location\[gps /{ if (match($0,/satellites=[0-9]+/)) print substr($0,RSTART+11,RLENGTH-11); exit }'; }
# Is a client requesting gps updates? GnssLocationProvider.dump prints
# "mStarted=true   (changed 1m2s ago)" once the HAL was started (also
# "mFixInterval=1000"); registrations are "listeners:" lines ending in
# "Request[gps @+1s HIGH_ACCURACY]" (" (inactive)" appended when idle).
parse_gps_requested() { awk '/^ *gps provider:/{g=1;next} /^ *[a-z_]+ provider( \[mock\])?:/{g=0} g && (/^ *mStarted=true/ || (/Request\[gps / && !/\(inactive\)/)){f=1} END{exit !f}'; }

# ---- evaluation of the log since start -------------------------------------
# stdin of each function is the text; results in globals
hal_first_fix_ms() { grep -oE 'first fix [0-9]+ ms' | tail -1 | grep -oE '[0-9]+'; }
hal_sv_count() { grep -oE 'first SV status: [0-9]+ satellites' | tail -1 | grep -oE '[0-9]+'; }
hal_started() { grep -qE 'gnss-hal-open.*: start$'; }
gnss_denials() { grep 'avc: *denied' | grep -E 'hal_gnss|gnss-hal-open|gnss' | sort -u; }

verdict() { # args: mode hal_started ttff svcount fixinfo ndenials ; prints verdict, returns 0 on PASS
	local mode=$1 st=$2 ttff=$3 sv=$4 fix=$5 nd=$6 why=
	[ "$mode" = Enforcing ] || [ $PERM = 1 ] || why="$why not-enforcing($mode);"
	[ "$st" = yes ] || why="$why no-request(HAL never logged start: no client asked for GPS);"
	[ -n "$ttff" ] || why="$why no-first-fix-line-in-HAL-log;"
	[ -n "$fix" ] || why="$why no-fresh-gps-location-in-dumpsys;"
	[ "$nd" = 0 ] || why="$why $nd-gnss-denials;"
	if [ -z "$why" ]; then echo "PASS: first fix ${ttff} ms after HAL start, ${sv:-?} satellites in first SV report, accuracy/age ${fix}, 0 GNSS denials ($mode)"; return 0; fi
	echo "FAIL:$why"; return 1
}

# Fresh = last gps location whose et is later than the /proc/uptime read at
# start (the same boottime clock). A location that existed before the run has
# a smaller et, so a cached fix never counts; without a valid start value
# nothing can be proven (BASEOK=0, verdict INCONCLUSIVE).
isnum() { [[ ${1:-} =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
evaluate() { # $1 = quiet progress (1) or final (0)
	local d fx acc et base age up
	d=$(AT=90 A dumpsys location) || d=
	fx=$(parse_gps_fix <<< "$d")
	DSAT=$(parse_gps_sats_used <<< "$d")
	base=$(A cat $STATE/gnss-baseline-up 2>/dev/null)
	acc=${fx%% *}; et=${fx##* }
	FIX=; BASEOK=1
	isnum "$base" || BASEOK=0
	if [ $BASEOK = 1 ] && [ -n "$fx" ] && isnum "$et" && awk -v e="$et" -v b="$base" 'BEGIN{exit !(e>b)}'; then
		up=$(A cat /proc/uptime | cut -d' ' -f1)
		age=$(awk -v u="${up:-0}" -v e="$et" 'BEGIN{a=u-e; printf "%d", (a<0?0:a)}')
		FIX="hAcc ${acc} m, age ~${age} s (boottime clock), ${DSAT:-?} satellites used in fix"
	fi
	LOGC=$(AT=90 A logcat -d -b all) || LOGC=
	TTFF=$(hal_first_fix_ms <<< "$LOGC")
	SV=$(hal_sv_count <<< "$LOGC")
	hal_started <<< "$LOGC" && STARTED=yes || STARTED=no
	DEN=$(gnss_denials <<< "$LOGC")
	NDEN=$(printf '%s' "$DEN" | grep -c .)
	CN0=$(parse_cn0 <<< "$d")
	DTTFF=$(parse_ttff_dump <<< "$d")
}

mode_now() { A getenforce; }

do_start() {
	local up m
	doha_adb_up || { echo "no adb device $S"; exit 2; }
	echo "SELinux: $(mode_now)"
	# Read the old location mode and the start uptime BEFORE changing anything;
	# no readable value means no restore and no fresh-fix proof: refuse.
	# a pending start (collect not run yet, or a killed run) holds the original
	# mode: reading the mode now would save its "true" and lose the original
	case $(A cat $STATE/gnss-prev-loc) in true|false)
		echo "refusing: a previous start's saved state is on the phone ($STATE/gnss-prev-loc); run \`$0 collect\` first, or restore by hand (see the header)" >&2; exit 2 ;; esac
	PREV_LOC=$(AT=20 A cmd location is-location-enabled)
	case $PREV_LOC in true|false) ;; *) echo "refusing: cannot read the location mode ('${PREV_LOC:-}')" >&2; PREV_LOC=; exit 2 ;; esac
	up=$(A cat /proc/uptime | cut -d' ' -f1)
	isnum "$up" || { echo "refusing: cannot read /proc/uptime, a fresh fix could not be told from a cached one" >&2; exit 2; }
	# state for `collect`, written before anything is changed; verified by reading back
	OWN_STATE=1
	A "echo '$up' > $STATE/gnss-baseline-up; echo '$PREV_LOC' > $STATE/gnss-prev-loc; echo '$APP' > $STATE/gnss-app" > /dev/null
	[ "$(A cat $STATE/gnss-baseline-up)" = "$up" ] || { echo "refusing: could not store the start baseline on the phone" >&2; exit 2; }
	LOC_CHANGED=1
	AT=20 A cmd location set-location-enabled true > /dev/null
	m=$(A cmd location is-location-enabled)
	echo "location enabled: $m (was $PREV_LOC, restored on exit)"
	A 'logcat -c -b all' > /dev/null
	if [ $COLD = 1 ]; then A cmd location providers send-extra-command gps delete_aiding_data > /dev/null; echo "cold start: aiding data deleted"; fi
	if [ -n "$APP" ]; then
		APP_LAUNCHED=1
		A "monkey -p '$APP' -c android.intent.category.LAUNCHER 1" > /dev/null && echo "launched $APP (needs ACCESS_FINE_LOCATION granted, force-stopped on exit)"
	else
		echo "no --app: assuming a client already requests GPS updates"
	fi
}

do_final() {
	local m; m=$(mode_now)
	echo "== GNSS fix check: S=$S, SELinux $m"
	[ -n "${DTTFF:-}" ] && echo "TTFF per dumpsys (GnssMetrics mean): ${DTTFF} s"
	[ -n "$CN0" ] && { echo "Cn0 lines from dumpsys (redacted):"; echo "$CN0"; }
	[ -n "$DEN" ] && { echo "GNSS denials:"; echo "$DEN" | redact | head -10; }
	if [ "${BASEOK:-0}" != 1 ]; then
		echo "INCONCLUSIVE: no valid start baseline on the phone (run start first, or adb failed): a cached fix cannot be told from a fresh one"
		return 3
	fi
	verdict "$m" "$STARTED" "$TTFF" "$SV" "$FIX" "$NDEN"
}

case $MODE in
start) install_traps; do_start; KEEP=1; exit 0 ;;
collect)
	install_traps; OWN_STATE=1
	# state saved by `start` on the phone: restore it when this evaluation ends
	PREV_LOC=$(A cat $STATE/gnss-prev-loc); APP=$(A cat $STATE/gnss-app)
	case $PREV_LOC in true|false) LOC_CHANGED=1 ;; *) PREV_LOC= ;; esac
	if [ -n "$APP" ] && [[ $APP =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$ ]]; then APP_LAUNCHED=1; else APP=; fi
	AT=90; evaluate 0; do_final; exit $? ;;
run)
	echo "OWNER STEP: the phone needs open sky; timeout ${TIMEOUT} s. Mobile data is not touched."
	if [ $YES != 1 ]; then
		[ -t 0 ] || { echo "refusing: no terminal for the 'phone outside?' confirmation (nohup/&/pipe); pass --yes once the phone is outside" >&2; exit 2; }
		read -r -p "Phone outside with sky view? Enter to start " _ || exit 2
	fi
	install_traps
	do_start
	t0=$(date +%s)
	while :; do
		sleep "$POLL" & wait $!
		evaluate 1
		el=$(( $(date +%s) - t0 ))
		echo "t=${el}s: HAL start=$STARTED, satellites(first report)=${SV:--}, first-fix-line=${TTFF:--}, gps fix=${FIX:+yes}${FIX:-no}, gnss denials=$NDEN"
		[ -n "$TTFF" ] && [ -n "$FIX" ] && break
		[ "$STARTED" = no ] && [ $el -ge 60 ] && { echo "HAL never started after 60 s: nothing requests GPS"; break; }
		[ $el -ge "$TIMEOUT" ] && { echo "timeout after ${TIMEOUT} s"; break; }
	done
	do_final; exit $? ;;
selftest)
	ok() { doha_expect "$@"; }
	ok serial_daily_phone_refused "$(doha_serial HIMAXUNIT1 2>/dev/null; echo $?)" 2
	# Synthetic: coordinates are made up (0.001, 0.002 style placeholders), not real.
	D=$(cat <<'X'
Location Manager State:
  Location Providers:
    gps provider:
      service: ProviderRequest[ON interval=1s]
      listeners:
        1000/android CRITICAL Request[gps @+1s HIGH_ACCURACY]
      last location=Location[gps 52.000000,5.000000 hAcc=4.5 et=+1h2m3s400ms alt=0.0 vAcc=8.0 vel=0.0 {Bundle[{satellites=7, meanCn0=31, maxCn0=40}]}]
      enabled=true
      mStarted=true   (changed +10s0ms ago)
      mFixInterval=1000
      GNSS_KPI_START
        Number of TTFF reports: 1
        TTFF mean (sec): 48.21
        Number of CN0 reports: 12
        Top 4 Avg CN0 mean (dB-Hz): 31.5
        Top 4 Avg CN0 standard deviation (dB-Hz): 2.1
      GNSS_KPI_END
    network provider:
      last location=Location[network 0.000000,0.000000 hAcc=900.0 et=+5s]
X
)
	ok parse_gps_fix "$(parse_gps_fix <<< "$D")" "4.5 3723.4"
	ok parse_gps_null "$(parse_gps_fix <<< $'gps provider:\n  last location=null')" ""
	ok parse_gps_not_network "$(parse_gps_fix <<< $'network provider:\n  last location=Location[gps 1.000000,2.000000 hAcc=1 et=+1s]')" ""
	ok cn0 "$(parse_cn0 <<< "$D")" $'Number of CN0 reports: 12\nTop 4 Avg CN0 mean (dB-Hz): 31.5'
	ok ttff_dump "$(parse_ttff_dump <<< "$D")" 48.21
	ok sats_used "$(parse_gps_sats_used <<< "$D")" 7
	ok sats_none "$(parse_gps_sats_used <<< $'gps provider:\n  last location=Location[gps 0.0,0.0 hAcc=1.0 et=+1s]')" ""
	parse_gps_requested <<< "$D" && r=yes || r=no; ok requested "$r" yes
	parse_gps_requested <<< $'gps provider:\n  listeners:\n    1000/x Request[gps @+1s] (inactive)\n  mStarted=false' && r=yes || r=no; ok not_requested "$r" no
	ok mock_skipped "$(parse_gps_fix <<< $'gps provider [mock]:\n  last location=Location[gps 0.0,0.0 hAcc=1.0 et=+1s]')" ""
	ok et_zero "$(parse_gps_fix <<< $'gps provider:\n  last location=Location[gps 0.0,0.0 hAcc=3.0 et=0]')" "3.0 0"
	ok et_days "$(parse_gps_fix <<< $'gps provider:\n  user 0:\n    last location=Location[gps 0.0,0.0 hAcc=3.0 et=+1d2h]')" "3.0 93600"
	ok redact "$(redact <<< 'x 11.111111,22.222222 y lat=11.1 lon=-2.5')" "x <latlon> y lat=<x> lon=<x>"
	L=$'I gnss-hal-open: start\nI gnss-hal-open: first SV status: 9 satellites\nI gnss-hal-open: first fix 48210 ms after start'
	ok ttff "$(hal_first_fix_ms <<< "$L")" 48210
	ok svcount "$(hal_sv_count <<< "$L")" 9
	hal_started <<< "$L" && r=yes || r=no; ok started "$r" yes
	ok denials "$(gnss_denials <<< $'avc: denied { read } scontext=u:r:hal_gnss_open:s0 tcontext=u:object_r:x:s0\navc: denied { read } scontext=u:r:shell:s0')" "avc: denied { read } scontext=u:r:hal_gnss_open:s0 tcontext=u:object_r:x:s0"
	ok verdict_pass "$(verdict Enforcing yes 48210 9 'hAcc 4.5 m' 0 | cut -c1-4)" PASS
	ok verdict_permissive "$(verdict Permissive yes 48210 9 'hAcc 4.5 m' 0 | cut -c1-4)" FAIL
	ok verdict_nofix "$(verdict Enforcing yes '' '' '' 0 | cut -c1-4)" FAIL
	ok verdict_denial "$(verdict Enforcing yes 1 9 'x' 2 | cut -c1-4)" FAIL
	ok verdict_norequest "$(verdict Enforcing no '' '' '' 0 | grep -c no-request)" 1
	# ---- phone-state cases: the script run against a fake adb --------------------
	# Fake state in $d: loc (location mode), uptime, dump (dumpsys location text),
	# nouptime / nolocread / nobasewrite / nodump (failures), log (every call).
	gfake() {
		local d=$1; mkdir -p "$d/bin" "$d/tmp"; echo TESTUNIT01 > "$d/serial"; echo "${2:-false}" > "$d/loc"
		echo "1000.00 2000.00" > "$d/uptime"; printf 'gps provider:\n  last location=null\n' > "$d/dump"
		cat > "$d/bin/adb" <<'FAKE'
#!/bin/bash
d=$(dirname "$(dirname "$0")"); echo "$*" >> "$d/log"
[ "$1" = -s ] && shift 2
case $1 in devices) printf 'List of devices attached\r\n%s\tdevice\r\n\r\n' "$(cat "$d/serial")"; exit 0 ;;
get-state) echo device; exit 0 ;; shell) shift ;; *) exit 0 ;; esac
c="$*"; case $c in *"; echo DOHA_EOT") c=${c%"; echo DOHA_EOT"}; trap 'echo DOHA_EOT' EXIT ;; esac
case "$c" in
getenforce) echo Enforcing ;;
"cmd location is-location-enabled") [ -e "$d/nolocread" ] || cat "$d/loc" ;;
"cmd location set-location-enabled "*) echo "${c##* }" > "$d/loc" ;;
"cat /proc/uptime") [ -e "$d/nouptime" ] || cat "$d/uptime" ;;
"dumpsys location") [ -e "$d/nodump" ] || cat "$d/dump" ;;
"logcat -d -b all") [ -e "$d/hallog" ] && cat "$d/hallog" ;;
"echo "*">"*|"cat /data/local/tmp/"*|"rm -f /data/local/tmp/"*)
	[ -e "$d/nobasewrite" ] && case $c in "echo "*) exit 0 ;; esac
	eval "${c//\/data\/local\/tmp/$d/tmp}" ;;
esac
exit 0
FAKE
		chmod +x "$d/bin/adb"
	}
	# grun dir args...: script in $d with the fake adb; stdin /dev/null; output in $d/out
	grun() {
		local d=$1; shift
		env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL GNSS_POLL=${GP:-0} DOHA_LOGS=$d/logs PATH=$d/bin:$PATH \
			timeout -k 2 60 bash "$0" "$@" > "$d/out" 2>&1 < /dev/null
	}
	GT=$(mktemp -d); trap 'rm -rf "$GT"' EXIT
	# fix fixture: et of the gps fix in seconds-of-boot form
	gfix() { printf 'gps provider:\n  last location=Location[gps 52.000000,5.000000 hAcc=4.5 et=%s alt=0.0 vAcc=8.0 vel=0.0 {Bundle[{satellites=7}]}]\n  mStarted=true\n' "$2" > "$1/dump"; }
	HAL=$'I gnss-hal-open: start\nI gnss-hal-open: first fix 48210 ms after start'
	# 1. fresh fix after start: PASS, location restored to the old mode (false), no app
	d=$GT/fresh; gfake $d false; gfix $d +20m; echo "$HAL" > $d/hallog
	grun $d run --yes --timeout 5; rc=$?
	ok fresh_pass "$rc $(grep -c '^PASS' $d/out) $(cat $d/loc)" "0 1 false"
	# 2. cached fix older than start (et 5 min < uptime 1000 s): never fresh -> FAIL, still restored
	d=$GT/cached; gfake $d true; gfix $d +5m; echo "$HAL" > $d/hallog
	grun $d run --yes --timeout 1; rc=$?
	ok cached_not_fresh "$rc $(grep -c 'no-fresh-gps-location' $d/out) $(cat $d/loc)" "1 1 true"
	# 3. no uptime at start: refuse, location untouched, never changed
	d=$GT/nouptime; gfake $d false; touch $d/nouptime; gfix $d +20m
	grun $d run --yes --timeout 1; rc=$?
	ok no_uptime_refused "$rc $(grep -c set-location $d/log) $(cat $d/loc)" "2 0 false"
	# 4. location mode unreadable: refuse before changing
	d=$GT/nolocread; gfake $d false; touch $d/nolocread
	grun $d run --yes --timeout 1; rc=$?
	ok no_locmode_refused "$rc $(grep -c 'set-location-enabled true' $d/log)" "2 0"
	# 5. baseline cannot be stored: refuse, nothing changed
	d=$GT/nobase; gfake $d false; touch $d/nobasewrite
	grun $d run --yes --timeout 1; rc=$?
	ok baseline_unstorable "$rc $(grep -c 'set-location-enabled true' $d/log) $(cat $d/loc)" "2 0 false"
	# 5b. second start while a first start's state is pending: refuse, saved original kept, location untouched
	d=$GT/restart; gfake $d true; echo false > $d/tmp/gnss-prev-loc; echo 1000.00 > $d/tmp/gnss-baseline-up
	grun $d start --yes; rc=$?
	ok second_start_refused "$rc $(cat $d/tmp/gnss-prev-loc) $(cat $d/loc) $(grep -c 'set-location-enabled' $d/log)" "2 false true 0"
	# 6. collect without a start baseline: INCONCLUSIVE (rc 3), a fix is not proof
	d=$GT/collect_nobase; gfake $d false; gfix $d +20m; echo "$HAL" > $d/hallog
	grun $d collect; rc=$?
	ok collect_inconclusive "$rc $(grep -c INCONCLUSIVE $d/out)" "3 1"
	# 7. start then collect: location stays on in between, collect restores it (+ app stopped)
	d=$GT/startcollect; gfake $d false; gfix $d +20m; echo "$HAL" > $d/hallog
	grun $d start --app org.example.gps; rc=$?; mid=$(cat $d/loc)
	ok start_keeps_state "$rc $mid $(grep -c 'am force-stop' $d/log)" "0 true 0"
	grun $d collect; rc=$?
	ok collect_restores "$rc $(cat $d/loc) $(grep -c "am force-stop 'org.example.gps'" $d/log) $(ls $d/tmp | wc -l)" "0 false 1 0"
	# 8. --app: launched app force-stopped on exit, quoted
	d=$GT/app; gfake $d false; gfix $d +20m; echo "$HAL" > $d/hallog
	grun $d run --yes --app org.example.gps --timeout 5
	ok app_stopped "$(grep -c "monkey -p 'org.example.gps'" $d/log) $(grep -c "am force-stop 'org.example.gps'" $d/log)" "1 1"
	# 9. bad --app, bad/zero/missing timeouts: exit 2, no adb call at all
	i=0
	for a in "--app x;reboot" "--app Foo" "--app a.b'c" "--timeout abc" "--timeout 0" "--timeout -5" "--timeout 5x" "--timeout" "--app"; do
		i=$((i + 1)); d=$GT/bad$i; gfake $d false
		grun $d run --yes $a; rc=$?
		ok "bad_arg_$i($a)" "$rc $(cat $d/log 2>/dev/null | wc -l)" "2 0"
	done
	d=$GT/envto; gfake $d false; TIMEOUT=abc grun $d run --yes; ok bad_env_timeout "$?" 2
	# 10. no terminal and no --yes: refuse, no adb shell, nothing changed
	d=$GT/noterm; gfake $d false
	grun $d run; rc=$?
	ok no_terminal_refused "$rc $(grep -c refusing $d/out) $(grep -c shell $d/log) $(cat $d/loc)" "2 1 0 false"
	# 11. signals during the wait loop: location restored, app stopped, once, even on a second signal
	for sg in TERM INT HUP TERM2; do
		d=$GT/sig$sg; gfake $d false; GP=1 gsig=${sg%2}
		env -u S -u SERIAL -u DOHA_SERIAL -u ANDROID_SERIAL --default-signal=INT,HUP GNSS_POLL=1 DOHA_LOGS=$d/logs PATH=$d/bin:$PATH \
			bash "$0" run --yes --app org.example.gps --timeout 300 > $d/out 2>&1 < /dev/null &
		pid=$!
		for _ in $(seq 100); do grep -q 'set-location-enabled true' $d/log 2>/dev/null && grep -q monkey $d/log && break; sleep 0.1; done
		kill -$gsig $pid 2>/dev/null; [ "$sg" = TERM2 ] && kill -TERM $pid 2>/dev/null
		for _ in $(seq 100); do kill -0 $pid 2>/dev/null || break; sleep 0.1; done
		kill -0 $pid 2>/dev/null && { kill -9 $pid; hung=hung; } || hung=gone
		wait $pid 2>/dev/null; rc=$?
		ok "signal_$sg" "$hung $(cat $d/loc) $(grep -c "am force-stop 'org.example.gps'" $d/log) $(grep -c 'set-location-enabled false' $d/log)" "gone false 1 1"
	done
	# 12. no mobile-data, settings or XTRA command in any phone call
	ok no_data_calls "$(cat $GT/*/log | grep -cE 'svc data|settings |xtra|force_xtra|tel:|input ')" 0
	doha_summary "selftest"; exit $? ;;
*) sed -n 2,40p "$0" | sed 's/^# \{0,1\}//' | sed -n '/^Usage/,/^Env/p'; exit 2 ;;
esac
