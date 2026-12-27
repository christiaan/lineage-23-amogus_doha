# Aperture UI helpers shared by camera-video-check.sh (#347) and
# video-long-238.sh (#238), sourced after lib/camera-dump.sh (ui_bounds,
# ui_labels). The caller defines A (guarded adb wrapper) and $LOG first.
# NOT pure, unlike camera-dump.sh and camera-thresholds.sh: ui_dump and
# tap_label call adb through A and write files under $LOG.
# no_label stays in each script: the recovery differs (the check retries the
# stop tap itself, the long run stops through rec_abort_stop on exit).

# ui_dump <tag>: uiautomator dump to $LOG/ui-<tag>.xml, labels to labels-<tag>.txt
ui_dump() {
	A shell 'uiautomator dump /sdcard/u.xml >/dev/null 2>&1'
	A shell cat /sdcard/u.xml | tr -d '\r' > "$LOG/ui-$1.xml"
	ui_labels "$LOG/ui-$1.xml" > "$LOG/labels-$1.txt"
}
# tap_label <regex> <tag>: tap the centre of the node labelled <regex> (see
# ui_bounds); 1 = no such label, 2 = unknown (empty or garbled dump, or bad
# bounds); nothing tapped in either case
tap_label() {
	ui_dump "$2"
	local b rc; b=$(ui_bounds "$LOG/ui-$2.xml" "$1"); rc=$?
	[ $rc = 0 ] || return $rc
	set -- $b
	[ $# = 4 ] || return 2
	case "$1$2$3$4" in *[!0-9]*) return 2 ;; esac
	A shell input tap $((($1+$3)/2)) $((($2+$4)/2)); return 0
}
