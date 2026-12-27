#!/bin/bash
# Host selftest of mesa/build-mesa.sh and build.sh's Mesa check (doha_android#87,
# backlog 833a): fake docker, pgrep and df in a temp dir, so no container and
# no build is started and no adb is called. A fake Mesa tree and NDK stand in
# for the real ones. Run: bash mainline/tests/mesa-build-selftest.sh
d=$(cd "$(dirname "$0")" && pwd)
A=$d/../android
w=$(mktemp -d "${TMPDIR:-/tmp}/mesa-selftest.XXXXXX") || exit 1
trap '[ -z "${KEEP:-}" ] && rm -rf "$w"' EXIT
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails+1)); }

mkdir "$w/bin" "$w/home" "$w/src" "$w/ndk"
H=$w/home
# --- fakes ---
cat > "$w/bin/docker" <<'X'
#!/bin/bash
echo "$*" >> "$FAKE_DIR/docker.log"
case $1 in
ps) case "$*" in *--filter*) printf '%s' "${FAKE_PSA:-}" ;; *) printf '%s' "${FAKE_PS:-}" ;; esac ;;
image) exit 0 ;;
stop) exit 0 ;;
run)
	out=$(printf '%s\n' "$@" | sed -n 's/^\(.*\):\/out$/\1/p' | head -1)
	case "$*" in
	*"meson setup"*)
		case ${FAKE_MODE:-} in
		fail) echo "ERROR: fake meson failure"; exit 1 ;;
		interrupt) kill -TERM "$PPID"; sleep 5; exit 1 ;;
		esac
		b=$out/build
		mkdir -p "$b/src/egl" "$b/src/mesa/glapi/es1api" "$b/src/mesa/glapi/es2api" "$b/src/gallium/targets/dri" "$b/src/freedreno/vulkan"
		for f in src/egl/libEGL_mesa.so src/mesa/glapi/es1api/libGLESv1_CM_mesa.so src/mesa/glapi/es2api/libGLESv2_mesa.so \
			src/gallium/targets/dri/libgallium_dri.so src/freedreno/vulkan/libvulkan_freedreno.so; do echo fake > "$b/$f"; done ;;
	esac ;;
*) echo "fake docker: unexpected $*" >&2; exit 1 ;;
esac
X
cat > "$w/bin/pgrep" <<'X'
#!/bin/sh
exit 1
X
cat > "$w/bin/df" <<'X'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfake 1 1 %s 1%% /\n' "${FAKE_FREE_KB:-104857600}"
X
chmod +x "$w/bin/"*
export FAKE_DIR=$w PATH=$w/bin:$PATH HOME=$H LOGDIR=$w/logs

# --- fake Mesa tree (git, clean) and NDK ---
git -C "$w/src" init -q && : > "$w/src/meson.build" && echo 26.1-fake > "$w/src/VERSION"
git -C "$w/src" add . && git -C "$w/src" -c user.name=t -c user.email=t@t commit -qm fake
nrev=$(sed -n 's/^NDK_REVISION=//p' "$A/mesa/pins.env")
mkdir -p "$w/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
: > "$w/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android35-clang"
chmod +x "$w/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android35-clang"
echo "Pkg.Revision = $nrev" > "$w/ndk/source.properties"
mkdir "$w/nopatches"
export MESA_PATCHES=$w/nopatches MESA_SRC=$w/src NDK=$w/ndk DOHA_MESA_ALLOW_UNPINNED=1
OUT=$H/android/mesa-out

# run NAME ENV... : run build-mesa.sh with extra env, log in $w/NAME.log, set rc
run() { local n=$1; shift; env "$@" bash "$A/mesa/build-mesa.sh" > "$w/$n.log" 2>&1 < /dev/null; rc=$?; }
refused() { # NAME WHY [env...]: exit 2 and the message
	local n=$1 why=$2; shift 2
	run "$n" "$@"
	[ $rc = 2 ] && grep -q 'build-mesa.sh: refusing' "$w/$n.log" && grep -q -- "$why" "$w/$n.log" && ok "$n refused" || { bad "$n: rc $rc, wanted refusal ($why)"; head -3 "$w/$n.log"; }
}

died() { # NAME WHY [env...]: die (exit 1) with WHY
	local n=$1 why=$2; shift 2
	run "$n" "$@"
	[ $rc = 1 ] && grep -q -- "$why" "$w/$n.log" && ok "$n refused" || { bad "$n: rc $rc, wanted die ($why)"; head -3 "$w/$n.log"; }
}
mkdir -p "$H/android" "$H/precious"
echo keep > "$H/precious/file"
refused out-root     'MESA_OUT=/' MESA_OUT=/
refused out-home     "MESA_OUT=$H" MESA_OUT="$H"
refused out-under-home-parent 'not under' MESA_OUT="$H/precious"
refused out-outside  'not under' MESA_OUT=/tmp/doha-mesa-selftest-never
refused out-root-itself 'not under' MESA_OUT="$H/android"
refused out-dotdot   'not under' MESA_OUT="$H/android/../precious"
mkdir -p "$H/android/foreign/lib64"; echo keep > "$H/android/foreign/lib64/x"
refused out-no-marker 'no .doha-mesa-out marker' MESA_OUT="$H/android/foreign"
[ -f "$H/android/foreign/lib64/x" ] && [ ! -e "$H/android/foreign/.doha-mesa-out" ] && ok "unmarked dir untouched" || bad "unmarked dir was modified"
[ -f "$H/precious/file" ] && ok "refused dirs untouched" || bad "precious file gone"
[ ! -s "$w/docker.log" ] && ok "no docker call before the guards passed" || bad "docker called: $(head -1 "$w/docker.log")"

refused busy   'build container still running' MESA_OUT="$OUT" FAKE_PS=$'doha-24-build\n'
refused no-disk 'free where' MESA_OUT="$OUT" FAKE_FREE_KB=1000
[ ! -e "$OUT" ] && ok "refusals before the guards created nothing" || bad "$OUT created by a refusal"
echo dirty >> "$w/src/VERSION"
died dirty-src 'uncommitted' MESA_OUT="$OUT" DOHA_MESA_ALLOW_UNPINNED=
git -C "$w/src" checkout -q VERSION
died pin-mismatch 'pinned' MESA_OUT="$OUT" DOHA_MESA_ALLOW_UNPINNED=
echo "Pkg.Revision = 1.2.3" > "$w/ndk/source.properties"
run ndk-rev MESA_OUT="$OUT"
[ $rc = 1 ] && grep -q 'NDK revision 1.2.3' "$w/ndk-rev.log" && ok "NDK revision mismatch refused" || bad "ndk-rev rc $rc"
echo "Pkg.Revision = $nrev" > "$w/ndk/source.properties"

# interrupted and failed builds leave no lib64 and no lib64.partial
run interrupted MESA_OUT="$OUT" FAKE_MODE=interrupt
{ [ $rc != 0 ] && [ ! -e "$OUT/lib64" ] && [ ! -e "$OUT/lib64.partial" ] && [ -f "$OUT/.doha-mesa-out" ]; } &&
	ok "interrupted build: no lib64, no lib64.partial, marker kept" || bad "interrupted: rc $rc, $(ls -A "$OUT")"
grep -q 'stop doha-mesa-build' "$w/docker.log" && ok "interrupt stops its own container" || bad "no docker stop"
run failed MESA_OUT="$OUT" FAKE_MODE=fail
{ [ $rc = 1 ] && [ ! -e "$OUT/lib64" ] && [ ! -e "$OUT/lib64.partial" ]; } && ok "failed build leaves no lib64" || bad "failed: rc $rc"
grep -q -- '--name doha-mesa-build' "$w/docker.log" && ok "containers are named doha-mesa-build" || bad "container not named"

# success
run good MESA_OUT="$OUT"
if [ $rc = 0 ] && [ -f "$OUT/lib64/.complete" ] && [ ! -e "$OUT/lib64.partial" ] && [ -f "$OUT/lib64/libEGL_mesa.so" ] &&
	grep -q '^mesa ' "$OUT/lib64/.complete" && grep -q '^date ' "$OUT/lib64/.complete"; then ok "successful build: lib64 with .complete"; else bad "good: rc $rc"; tail -3 "$w/good.log"; fi
( . "$A/build-guards.sh"; die() { echo "$*"; exit 1; }; HERE=$A; check_mesa_out "$OUT" ) > "$w/chk.log" 2>&1 && ok "check_mesa_out accepts it" || bad "check_mesa_out refused a good dir: $(cat "$w/chk.log")"
# an interrupted rebuild keeps the previous complete lib64
run interrupted2 MESA_OUT="$OUT" FAKE_MODE=interrupt
{ [ -f "$OUT/lib64/.complete" ] && [ ! -e "$OUT/lib64.partial" ]; } && ok "interrupted rebuild keeps the previous lib64" || bad "interrupted2 damaged lib64"
# adopting an old dir
mkdir -p "$H/android/old/lib64"; echo x > "$H/android/old/lib64/libEGL_mesa.so"
run adopt MESA_OUT="$H/android/old" DOHA_MESA_ADOPT=1
[ $rc = 0 ] && [ -f "$H/android/old/lib64/.complete" ] && ok "DOHA_MESA_ADOPT=1 adopts and rebuilds" || bad "adopt rc $rc"

# build.sh's check: lib64 without .complete (an old or interrupted dir) refused
chk() { ( . "$A/build-guards.sh"; die() { echo "build.sh: $*"; exit 1; }; HERE=$A; check_mesa_out "$1" ) 2>&1; }
mkdir -p "$w/o1/lib64"; : > "$w/o1/lib64/libEGL_mesa.so"
r=$(chk "$w/o1") && bad "lib64 without .complete accepted" || { echo "$r" | grep -q 'no .complete marker' && ok "lib64 without .complete refused (clear message)" || bad "message: $r"; }
cp -a "$OUT" "$w/o2"; echo tamper >> "$w/o2/lib64/libEGL_mesa.so"
r=$(chk "$w/o2") && bad "tampered lib64 accepted" || { echo "$r" | grep -q SHA256SUMS && ok "tampered lib64 refused" || bad "message: $r"; }
n=$(grep -c 'check_mesa_out' "$A/build.sh")
[ "$n" -ge 2 ] && grep -q 'libEGL_mesa.so" \] || die' "$A/build.sh" 2>/dev/null && bad "build.sh still has the old libEGL-only check" || { [ "$n" -ge 2 ] && ok "build.sh calls check_mesa_out ($n times), no libEGL-only check" || bad "build.sh does not call check_mesa_out"; }

# --- name collision: a container of that name exists (not ours): refuse, never stop it
: > "$w/docker.log"
refused name-collision 'a container named doha-mesa-build exists' MESA_OUT="$H/android/collide" FAKE_PSA=doha-mesa-build
grep -q '^stop' "$w/docker.log" && bad "collision: docker stop was called" || ok "collision: other container not stopped"
grep -q '^run' "$w/docker.log" && bad "collision: docker run was called" || ok "collision: no docker run"
[ ! -e "$H/android/collide" ] && ok "collision: nothing created" || bad "collision created files"

# --- adopt (no docker, no rebuild, nothing deleted)
mk_old() { # DIR: an old-style output dir, checksummed, no markers
	mkdir -p "$1/lib64" "$1/src"; echo keepme > "$1/src/f"
	for f in libEGL_mesa libGLESv2_mesa; do echo "so $f" > "$1/lib64/$f.so"; done
	echo "26.1-old (abc)" > "$1/lib64/MESA_VERSION"
	(cd "$1/lib64" && sha256sum ./*.so > SHA256SUMS)
}
: > "$w/docker.log"
mk_old "$H/android/adopt-ok"
env MESA_OUT="$H/android/adopt-ok" bash "$A/mesa/build-mesa.sh" adopt > "$w/a2.log" 2>&1 < /dev/null; rc=$?
c=$H/android/adopt-ok/lib64/.complete
{ [ $rc = 0 ] && [ -f "$H/android/adopt-ok/.doha-mesa-out" ] && grep -qx 'adopted=1' "$c" && grep -q '^mesa 26.1-old (abc)' "$c" &&
  grep -q '^date ' "$c" && grep -q 'not built from pins.env' "$c" && [ -f "$H/android/adopt-ok/src/f" ] && [ ! -s "$w/docker.log" ]; } &&
	ok "adopt writes both markers, no docker, nothing deleted" || { bad "adopt rc $rc"; cat "$w/a2.log"; }
r=$(chk "$H/android/adopt-ok") && ok "build.sh check accepts adopted lib64" || bad "adopted lib64 refused: $r"
cat > "$w/chk2.sh" <<Y
. "$A/build-guards.sh"; mesa_adopted_note "$H/android/adopt-ok"
Y
bash "$w/chk2.sh" 2>&1 | grep -q 'adopted, not built from the pin' && ok "build.sh notes the libs were adopted" || bad "no adopted note"
bash "$w/chk2.sh" > /dev/null 2>&1 < /dev/null
mk_old "$H/android/adopt-bad1"; echo tamper >> "$H/android/adopt-bad1/lib64/libEGL_mesa.so"
mk_old "$H/android/adopt-bad2"; rm "$H/android/adopt-bad2/lib64/libGLESv2_mesa.so"
mk_old "$H/android/adopt-bad3"; echo extra > "$H/android/adopt-bad3/lib64/libextra.so"
mk_old "$H/android/adopt-bad4"; rm "$H/android/adopt-bad4/lib64/SHA256SUMS"
for n in 1 2 3 4; do
	env MESA_OUT="$H/android/adopt-bad$n" bash "$A/mesa/build-mesa.sh" adopt > "$w/b$n.log" 2>&1 < /dev/null; rc=$?
	{ [ $rc = 1 ] && grep -q 'adopt:' "$w/b$n.log" && [ ! -e "$H/android/adopt-bad$n/.doha-mesa-out" ] && [ ! -e "$H/android/adopt-bad$n/lib64/.complete" ]; } &&
		ok "adopt-bad$n refused, nothing written" || { bad "adopt-bad$n rc $rc"; cat "$w/b$n.log"; }
done
env MESA_OUT=/tmp/x bash "$A/mesa/build-mesa.sh" adopt > "$w/b5.log" 2>&1 < /dev/null; [ $? = 2 ] && ok "adopt validates MESA_OUT" || bad "adopt skipped the MESA_OUT guard"
[ ! -s "$w/docker.log" ] && ok "adopt never called docker" || bad "docker called by adopt"

[ $fails = 0 ] && { echo "mesa-build-selftest: all ok"; exit 0; }
echo "mesa-build-selftest: $fails failed"; exit 1
