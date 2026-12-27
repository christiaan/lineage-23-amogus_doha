#!/vendor/bin/sh
# doha on a mainline kernel (doha_android#225, S3): the vendor.hexagonrpcd
# service (doha-sensors.rc). Waits for the ADSP, runs hexagonrpcd on the
# tree doha-sensors-prep built, and runs it again when it exits (ADSP
# restart; what hexagonrpcd does then is untested).
#
# The ADSP is started by doha-audio-init (post-fs, "if offline"); this
# only waits for state=running, and starts it itself after 20 s of
# waiting, in case the audio service is gone. A second start on a running
# ADSP fails harmlessly (EBUSY); the audio script starts only from
# offline, so neither script has to know of the other.
tag=doha-sensors
tree=${DOHA_SENSORS_TREE:-/data/vendor/sensors/tree}
waited=0
kmsg=${DOHA_KMSG:-/dev/kmsg}
# Bounded waits (polls of 0.5 s; 120 = 60 s) for the ADSP remoteproc to
# exist and for the fastrpc node: then log, tell kmsg and exit 1 (init
# restarts the service, throttled, and the wait starts again).
limit=${DOHA_SENSORS_WAIT_POLLS:-120}
# the 32-bit sh (#256): an empty, text or 10+ digit limit would make `-ge` false
# for ever (no give-up); fall back to the default
case $limit in ''|*[!0-9]*) limit=120 ;; esac
[ ${#limit} -le 9 ] || limit=120
nowait=0
nonode=0
die() {
	log -p e -t $tag "$1"
	echo "$tag: $1" > "$kmsg" 2>/dev/null
	exit 1
}

adsp_state() {
	local r
	for r in ${DOHA_REMOTEPROC:-/sys/class/remoteproc}/remoteproc*; do
		if [ "$(cat "$r/name" 2>/dev/null)" = adsp ]; then
			echo "$r"
			return 0
		fi
	done
	return 1
}

while :; do
	r=$(adsp_state)
	if [ -z "$r" ]; then
		nowait=$((nowait + 1))
		[ "$nowait" -ge "$limit" ] && die "no remoteproc named adsp after $nowait polls, giving up"
		sleep 0.5
		continue
	fi
	nowait=0
	st=$(cat "$r/state" 2>/dev/null)
	if [ "$st" != running ]; then
		waited=$((waited + 1))
		if [ "$st" = offline ] && [ "$waited" -ge 40 ]; then
			log -p w -t $tag "ADSP still offline after 20 s, starting it"
			echo start > "$r/state"
			waited=0
		fi
		sleep 0.5
		continue
	fi
	# The plain node; the -secure one only if it is missing (init.c).
	dev=${DOHA_DEVDIR:-/dev}/fastrpc-adsp
	[ -e "$dev" ] || dev=${DOHA_DEVDIR:-/dev}/fastrpc-adsp-secure
	if [ ! -e "$dev" ]; then
		nonode=$((nonode + 1))
		[ "$nonode" -ge "$limit" ] && die "no fastrpc-adsp node in ${DOHA_DEVDIR:-/dev} after $nonode polls, giving up"
		sleep 0.5
		continue
	fi
	nonode=0
	[ -d "$tree" ] || die "tree $tree missing (doha-sensors-prep failed?), not starting hexagonrpcd"
	log -p i -t $tag "ADSP running, hexagonrpcd -f $dev -d adsp -s -R $tree"
	${DOHA_HEXAGONRPCD:-/vendor/bin/hexagonrpcd} -f "$dev" -d adsp -s -R "$tree"
	log -p w -t $tag "hexagonrpcd exited ($?), waiting for the ADSP again"
	waited=0
	sleep 2
done
