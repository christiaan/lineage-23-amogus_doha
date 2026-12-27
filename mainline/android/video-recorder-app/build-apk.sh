#!/bin/bash
# Build DohaVideoRecorder.apk on the host without gradle or an SDK (#238),
# using only prebuilt tools from a LineageOS tree (read-only): JDK, android.jar,
# aapt2, d8, zipalign, apksigner and the AOSP test key.
# Usage: build-apk.sh [outdir]   (default: $TMPDIR or /tmp; never inside the repo)
# Override by env: TREE, JDK, ANDROID_JAR, SDKTOOLS, KEYDIR.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-${TMPDIR:-/tmp}/video-recorder-app-build}
TREE=${TREE:-$HOME/android/doha-24.0}
JDK=${JDK:-$TREE/prebuilts/jdk/jdk21/linux-x86}
ANDROID_JAR=${ANDROID_JAR:-$TREE/prebuilts/sdk/37.0/public/android.jar}
SDKTOOLS=${SDKTOOLS:-$TREE/prebuilts/sdk/tools/linux}
KEYDIR=${KEYDIR:-$TREE/build/make/target/product/security}
for f in "$JDK/bin/javac" "$JDK/bin/java" "$ANDROID_JAR" "$SDKTOOLS/bin/aapt2" \
         "$SDKTOOLS/bin/zipalign" "$SDKTOOLS/lib/d8.jar" "$SDKTOOLS/lib/apksigner.jar" \
         "$KEYDIR/testkey.pk8" "$KEYDIR/testkey.x509.pem"; do
  [ -e "$f" ] || { echo "missing: $f" >&2; exit 1; }
done
case $(realpath -m "$out") in "$(git -C "$here" rev-parse --show-toplevel)"/*)
  echo "outdir must be outside the repo" >&2; exit 1;; esac
# only ever delete a dir this script made: it carries a marker file
if [ -e "$out" ] && [ ! -e "$out/.doha-recorder-build" ]; then
  [ -z "$(ls -A "$out" 2>/dev/null)" ] || { echo "$out exists and was not made by this script; refusing to delete it" >&2; exit 1; }
fi
rm -rf -- "${out:?}"; mkdir -p "$out/classes"; : > "$out/.doha-recorder-build"
"$SDKTOOLS/bin/aapt2" link --manifest "$here/AndroidManifest.xml" -I "$ANDROID_JAR" \
  --min-sdk-version 35 --target-sdk-version 37 -o "$out/base.apk"
"$JDK/bin/javac" -cp "$ANDROID_JAR" --release 21 -d "$out/classes" $(find "$here/src" -name '*.java')
"$JDK/bin/java" -cp "$SDKTOOLS/lib/d8.jar" com.android.tools.r8.D8 --lib "$ANDROID_JAR" \
  --min-api 35 --output "$out" $(find "$out/classes" -name '*.class')
cp "$out/base.apk" "$out/unaligned.apk"
(cd "$out" && "$JDK/bin/jar" uf unaligned.apk classes.dex)
"$SDKTOOLS/bin/zipalign" -f -p 4 "$out/unaligned.apk" "$out/aligned.apk"
"$JDK/bin/java" -jar "$SDKTOOLS/lib/apksigner.jar" sign --key "$KEYDIR/testkey.pk8" \
  --cert "$KEYDIR/testkey.x509.pem" --out "$out/DohaVideoRecorder.apk" "$out/aligned.apk"
"$JDK/bin/java" -jar "$SDKTOOLS/lib/apksigner.jar" verify -v "$out/DohaVideoRecorder.apk"
"$SDKTOOLS/bin/aapt2" dump badging "$out/DohaVideoRecorder.apk" | grep -E "^(package|minSdk|sdkVersion|targetSdk|uses-permission|launchable|application-label)"
sha256sum "$out/DohaVideoRecorder.apk"
