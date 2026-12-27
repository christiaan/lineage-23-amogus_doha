# Parsers for camera-video-check.sh (#347), sourced; no adb, no eval, no writes (pure functions
# on files) so the selftest can run them on tests/fixtures/camera-video/ (real excerpts
# of `dumpsys media.camera` and Aperture's uiautomator dumps).

# Status convention (backlog 835a, #347): a dump that is missing, empty or has
# no recognisable content is UNKNOWN, never "absent": ui_bounds/ui_has return 2
# for it (1 = label not on screen, 0 = found), dump_fps_ranges/dump_target_fps
# print "unknown". Callers must not read unknown as a negative result.

# dumpsys media.camera prints an int32 array as lines of flat numbers after
# the key line: "aeAvailableTargetFpsRange (10014): int32[6]" then
# "[15 30 30 30 ]" "[60 60 ]" = ranges (15,30) (30,30) (60,60), the
# pairs run on across lines. One output line per HAL device block:
# "libcamera/0: 15-30 30-30 60-60". A block whose list is cut off (odd number
# of values, or none) prints "libcamera/N: unknown". A missing or empty file
# prints "unknown" and returns 2; a dump without the key prints nothing, rc 0.
dump_fps_ranges() {
	if [ ! -r "$1" ] || { [ -f "$1" ] && [ ! -s "$1" ]; }; then echo unknown; return 2; fi
	awk '
	function emit() { if (n == 0 || n % 2) { print dev ": unknown"; return } s = ""; for (i = 0; i + 1 < n; i += 2) s = s (s == "" ? "" : " ") v[i] "-" v[i+1]; print dev ": " s }
	/^== Camera HAL device .* static information/ { match($0, /libcamera\/[0-9]+/); dev = substr($0, RSTART, RLENGTH); next }
	/aeAvailableTargetFpsRanges \([0-9a-f]+\): int32/ { grab = 1; n = 0; delete v; next }
	grab && /^[ \t]+\[[0-9 ]*\][ \t]*$/ { gsub(/[\[\]]/, ""); for (i = 1; i <= NF; i++) v[n++] = $i; next }
	grab { emit(); grab = 0 }
	END { if (grab) emit() }
	' "$1"
}

# the aeTargetFpsRange of the latest request/frame in a client dump, value on
# the next line: "[15 30 ]" -> "15-30" (one line per occurrence). Missing or
# empty file: "unknown", rc 2 (no dump). A dump without any value: "unknown",
# rc 3 (nothing to say about what the app asked).
dump_target_fps() {
	# (a pipe such as /dev/stdin is read as it is: only a regular empty file is "no dump")
	if [ ! -r "$1" ] || { [ -f "$1" ] && [ ! -s "$1" ]; }; then echo unknown; return 2; fi
	local o
	o=$(awk '/android\.control\.aeTargetFpsRange \(/ { g = 1; next }
	g && /\[[0-9]+ [0-9]+ *\]/ { gsub(/[\[\]]/, ""); print $1 "-" $2; g = 0 }' "$1")
	if [ -z "$o" ]; then echo unknown; return 3; fi
	echo "$o"
}

# ui_bounds XML REGEX: bounds "l t r b " (4 integers) of the first node whose
# text or content-desc equals REGEX (anchored, case-insensitive: Aperture shows
# "VIDEO" where the string is "Video"). Returns 1 when no node has the label,
# 2 (unknown, nothing printed) for a missing, empty or node-less dump or a
# missing or malformed bounds attribute (not 4 integers).
ui_bounds() {
	[ -s "$1" ] && grep -q '<node' "$1" 2>/dev/null || return 2
	local node line b
	node=$(sed 's/<node/\n<node/g' "$1" | grep -iE "(text|content-desc)=\"($2)\"" | head -1)
	[ -n "$node" ] || return 1
	line=$(echo "$node" | grep -oE 'bounds="[^"]*"' | head -1)
	[ -n "$line" ] || return 2
	echo "$line" | grep -qE '^bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"$' || return 2
	b=$(echo "$line" | grep -oE '[0-9]+' | tr '\n' ' ')
	echo "$b"
}
# ui_has XML REGEX: 0 found, 1 label absent, 2 unknown (see ui_bounds)
ui_has() { ui_bounds "$1" "$2" > /dev/null; }
# all text/content-desc labels, for the log
ui_labels() { sed 's/<node/\n<node/g' "$1" | grep -oE '(text|content-desc)="[^"]+"' | sort -u; }
