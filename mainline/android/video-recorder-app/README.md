# DohaVideoRecorder (#238)

Minimal camera2 + `MediaRecorder` test app for long video recordings on the
mainline image. Aperture (CameraX) crashes on a stop/resume ("Trying to
rebind camera while camera is not in IDLE state", CAMERA.md 6.1.5), so it
cannot be used for the 175 s recording with playback. This app has one
Activity, no AndroidX/CameraX, no audio (no mic permission, no sound).

Package `org.doha.videorecorder`, activity `.RecordActivity`, permission
`CAMERA` only, `targetSdk 37` (the 24.0 tree has `prebuilts/sdk/37.0`;
Android 17), `minSdk 35`. Log tag `DohaRec`.

## Build

Host build without gradle or an SDK: `./build-apk.sh [outdir]` (outdir
outside the repo; tools are found in `~/android/doha-24.0`, override with
`TREE`, `JDK`, `ANDROID_JAR`, `SDKTOOLS`, `KEYDIR`). It runs aapt2 link
(minSdk 35, targetSdk 37), javac `--release 21` against
`prebuilts/sdk/37.0/public/android.jar`, d8 (`--min-api 35`), zipalign `-p 4`
and apksigner with the AOSP test key, then verifies the signature and prints
the badging. Built 2026-12-22: package `org.doha.videorecorder`,
`minSdkVersion 35`, `targetSdkVersion 37`, permission `CAMERA`, activity
`.RecordActivity` (no launcher icon: start it with `am start`, see Use),
signature v3 verifies, sha256
`f31125a881d5ce71f1144f07a3f9a092e018da752ba1e297b896aedd4ae0ca27`
(the hash can change with the tool versions). No APK is committed.

Alternatively build in the product tree: `Android.bp` defines
`DohaVideoRecorder` (`android_app`, `sdk_version: "current"`,
`platform_apis: false`, platform test key); add it to `PRODUCT_PACKAGES` or
`m DohaVideoRecorder`.

## Use

```
adb install -r DohaVideoRecorder.apk          # skip if built into the image
adb shell pm grant org.doha.videorecorder android.permission.CAMERA
adb logcat -c
adb shell am start -n org.doha.videorecorder/.RecordActivity \
    --ei seconds 180 --es size 1920x1080 --ei fps 30 --es camera 0
adb logcat -d -s DohaRec                      # follow with logcat -s DohaRec
# stop early (the clip is finalised, the activity finishes):
adb shell am broadcast -a org.doha.videorecorder.STOP -p org.doha.videorecorder
# clip (a path is logged on the FILE line):
adb pull /sdcard/Android/data/org.doha.videorecorder/files/rec-*.mp4 .
```

Extras (defaults): `seconds` 60, `size` `1920x1080`, `fps` 30, `camera` `0`.
A size not offered for `MediaRecorder`, a missing fps range or a missing camera
id falls back (largest size within the request; closest range; first back
camera) and logs `fallback: <reason>`.

Log lines: `request:`, `camera ids:`, `recorder sizes:`, `fps ranges:`,
`using camera`, `START <file> for N s`, `first frame after N ms`,
`progress N s, frames F, bytes B` (every 60 s), `STOP (<why>) after N ms`,
`FILE <path> bytes B`, `DONE ok|failed`, and `FAIL: ...` on errors. The file
is `rec-<yyyyMMdd-HHmmss>-<W>x<H>-<fps>fps.mp4`, H.264 in MPEG-4, 
no audio track. The screen stays on and the activity is portrait; no preview
is shown (a HAL that needs a preview stream would need a dummy
`SurfaceTexture` added in `createSession`).

## Use from video-long-238.sh

`video-long-238.sh --app [--apk <file>] <run> [seconds]` (done 2026-12-22,
selftest only, not run on the phone) drives this app; Aperture is still the
default. The `--app` branch does: `pm grant` once, `am start ... --ei seconds $D`,
wait for `DONE` in `logcat -s DohaRec` (timeout D + 30 s), take the path from
the `FILE` line, `adb pull` it and run the existing `clip` check
(`video-long-238.sh clip <file> 175`) and `video-long-238-check.py`. No
shutter taps and no Aperture liveness check are needed. The liveness check
is "the app's pid is alive and `dumpsys media.camera` lists
`org.doha.videorecorder`". With `--player`, the split-screen player can run
on top: this app has no CameraX lifecycle rebind, but a stop/resume of the
activity still ends the recording (`configChanges` covers resizes; the
app has `singleTask`), so check the `STOP (...)` reason in the log (`--app` refuses `--player`, and
any `STOP (` reason other than `time up` is a FAIL). Pausing
(backgrounding) stops the clip cleanly and logs `stopped: activity paused`.
