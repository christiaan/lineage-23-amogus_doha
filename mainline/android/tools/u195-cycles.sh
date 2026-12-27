#!/system/bin/sh
# RETIRED (backlog 646, doha_android#87): this script predates the suspend
# rule (skill "Hardware rules"): it wrote the RTC wakealarm as "echo 0;
# echo +M" without clamping to the bring-up timer deadline, never read the
# arm back and left no re-arm on exit, so a killed run could leave the phone
# with no wake source. It now refuses to run. The old body is in git history
# (commit before this one).
# Use instead:
#   - doha_cycles.sh (rootdir/test/, started by the init service on
#     debug.doha.cycles=N,WAKE): RTC-wake s2idle cycles under the alarm rules;
#   - tools/c620-cable-suspend.sh N WAKE (or "hold SECONDS"): the same with
#     the cable in, USB soft-disconnected for the suspend.
echo "u195-cycles.sh is retired: it predates the suspend rule. Use doha_cycles.sh (debug.doha.cycles=N,WAKE) or tools/c620-cable-suspend.sh, see docs/mainline/SLEEP.md" >&2
exit 2
