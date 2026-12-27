# Limits shared by the camera video scripts (doha_android#347/#239/#238,
# backlog item 111). Plain KEY=VALUE lines only, no code and no $ expansion:
# the shell scripts SOURCE this file, video-long-238-check.py PARSES it
# (video-long-238-check.py: load_thresholds). Change a limit here, not in
# the scripts. Why each value: docs/mainline/CAMERA.md (sections named below).
#
# Run and log naming is not set here: every script takes <runname> and
# writes ~/doha/mainline/logs/<runname>/<tool dir>/ through doha_logdir in
# lib/doha-test.sh (tool dirs: video, video-long).

# 60 fps goal of the mode B recording ("C4 second rear mode", #347); a
# recording at 30 fps is mode A or no 60 fps range, below 30 the softISP
# is too slow. camera-video-check.sh picks the app's option by this label.
VIDEO_FPS_TARGET=60
VIDEO_FPS_MODE_A=30

# Longest accepted gap between two frames of a recording, in ms (#239 fault
# section): p1221z's 1-2 drops of 67 ms and p1221x's 100.1 ms double drops
# (3 periods at 30 fps) must pass, the ~1 s CAMSS jumps must fail.
VIDEO_GAP_MAX_MS=120
# Interval stdev as a percent of the median interval: 60 and 30 fps pass,
# a 2x spread means dropped frames.
VIDEO_JITTER_MAX_PCT=35
# Aperture's 1080p video size and the shortest long recording (#238 run is
# 185 s, so 175 s leaves room for the stop tap).
VIDEO_SIZE=1920x1080
VIDEO_LONG_MIN_DUR_S=175

# The tagged BT.709 clip's red block on a screencap (#238, CAMERA.md
# "colour"): pure red is r>=RED_R_MIN, g and b <= RED_GB_MAX, at least
# RED_MIN_PIXELS pixels. The untagged-clip shift (255,58,0) fails it.
RED_R_MIN=235
RED_GB_MAX=25
RED_MIN_PIXELS=2000
