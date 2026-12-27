#!/bin/bash
# Host selftest of the audio HAL's call audio (doha_android#982): which gain the
# earpiece and the speaker get, and when. DohaCallAudio.cpp exists only as
# patches/hardware/interfaces/*.patch, so it is put together from those and built
# with stub headers (call-audio-hal/). Its real worker thread runs against a mock
# sound card, with the thread sanitizer when there is one. Takes about 40 s.
# Needs g++ and git, no Android tree and no phone.
# Run: bash mainline/android/tests/doha-call-audio-hal-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
command -v g++ > /dev/null || { echo "SKIP: no g++"; exit 0; }
t=$(mktemp -d) || exit 1
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/src" "$t/inc/android-base" "$t/inc/hardware_legacy" "$t/inc/tinyalsa"
# a repository of its own, so that git apply works outside one
git init -q "$t/src" || exit 1
for p in "$here"/../patches/hardware/interfaces/*.patch; do
	git -C "$t/src" apply --include='*/DohaCallAudio.*' "$p" || { echo "FAIL $p does not apply"; exit 1; }
done
d=$t/src/audio/aidl/default/primary
# the card's identity is the inode of its control node: any file does
sed -i "s|/dev/snd/controlC|$t/controlC|" "$d/DohaCallAudio.cpp"
grep -q "$t/controlC" "$d/DohaCallAudio.cpp" || { echo "FAIL control node path not found"; exit 1; }
: > "$t/controlC0"
for h in Log.h android-base/properties.h hardware_legacy/power.h tinyalsa/mixer.h tinyalsa/pcm.h; do
	echo '#include "stub.h"' > "$t/inc/$h"
done
echo 'int main() { return 0; }' > "$t/e.cpp"
san=
g++ -fsanitize=thread "$t/e.cpp" -o "$t/e" 2> /dev/null && "$t/e" 2> /dev/null && san=-fsanitize=thread
g++ -DCONTROL_NODE="\"$t/controlC0\"" -std=c++20 -Wall -Wextra -Werror -O1 $san -I"$t/inc" -I"$here/call-audio-hal" -I"$d" \
	"$d/DohaCallAudio.cpp" "$here/call-audio-hal/test.cpp" -o "$t/test" -lpthread || exit 1
"$t/test"
