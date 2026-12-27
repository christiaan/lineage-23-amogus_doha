# Guards of mainline/android/build.sh (doha_android#87, backlog 825a): sourced
# by build.sh, mesa/build-mesa.sh and by container-build-selftest.sh, which runs them with fake
# docker, pgrep and df. Needs die() from the caller; refusals exit 2.
# Nothing here starts, stops or kills anything.

# GUARD_NAME: the caller sets it to its own name (build-mesa.sh does)
refuse() { echo "${GUARD_NAME:-android/build.sh}: refusing: $*" >&2; exit 2; }

# Disk space allows one Android build at a time, and it must be the only
# thing using the machine. Fails closed: if docker, pgrep or df can't
# answer, the answer is "no".
check_idle() {
	local names busy
	names=$(docker ps --format '{{.Names}}' 2>&1) ||
		refuse "docker ps failed (daemon down?), so a running build can't be ruled out: $names"
	busy=$(printf '%s\n' "$names" | grep -E -- '-build$' || true)
	[ -z "$busy" ] || refuse "build container still running: $(echo $busy)"
	local rc=0 procs
	# bracketed first letters: the pattern doesn't match this pgrep itself
	procs=$(pgrep -fl '[s]oong_ui|[r]epo sync|(^|/)[n]inja( |$)') || rc=$?
	case $rc in
	0) refuse "a host build or sync is running: $(echo "$procs" | head -3 | tr '\n' ';')" ;;
	1) ;;
	*) refuse "pgrep failed (rc $rc), so a host build can't be ruled out" ;;
	esac
}

# df's free space in GiB of the filesystem holding $1 (or its nearest
# existing parent)
free_gib() {
	local p=$1 kb
	while [ ! -e "$p" ] && [ "$p" != / ]; do p=$(dirname "$p"); done
	kb=$(df -Pk "$p" 2>/dev/null | awk 'NR==2{print $4}')
	case $kb in ''|*[!0-9]*) refuse "can't read the free space of $p" ;; esac
	echo $((kb / 1048576))
}

# A full build adds ~20-30G of out/ and logs; finished image dirs are
# 1.4G (boot + super images). DOHA_MIN_FREE_GB overrides the 30G default.
check_disk() {
	local min=${DOHA_MIN_FREE_GB:-30} p g
	case $min in ''|*[!0-9]*) die "DOHA_MIN_FREE_GB must be a number" ;; esac
	for p in "$@"; do
		g=$(free_gib "$p")
		[ "$g" -ge "$min" ] || refuse "only ${g}G free where $p lives, need ${min}G (DOHA_MIN_FREE_GB)"
	done
}

# A Mesa output dir ($1) that build-mesa.sh finished: lib64/.complete is
# written last, after lib64.partial was checked and renamed. libEGL_mesa.so
# alone proves nothing: an interrupted run leaves half a set (#87, backlog 833a).
check_mesa_out() {
	local d=$1/lib64
	[ -f "$d/.complete" ] ||
		die "$d has no .complete marker: no finished Mesa build there, or an old or interrupted one (run: $HERE/mesa/build-mesa.sh)"
	[ -f "$d/libEGL_mesa.so" ] || die "$d/.complete exists but libEGL_mesa.so is missing; rebuild with $HERE/mesa/build-mesa.sh"
	(cd "$d" && sha256sum -c --quiet SHA256SUMS > /dev/null 2>&1) ||
		die "$d does not match its SHA256SUMS; rebuild with $HERE/mesa/build-mesa.sh"
}

# One line when lib64 was adopted by `build-mesa.sh adopt` (not built from the pin)
mesa_adopted_note() {
	[ -f "$1/lib64/.complete" ] && grep -qx 'adopted=1' "$1/lib64/.complete" &&
		echo "note: the Mesa libs in $1/lib64 were adopted, not built from the pin (pins.env)" >&2
	return 0
}
