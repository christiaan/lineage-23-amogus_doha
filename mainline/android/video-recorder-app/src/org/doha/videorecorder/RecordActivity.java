package org.doha.videorecorder;

import android.Manifest;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.MediaRecorder;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.util.Range;
import android.util.Size;
import android.util.Log;
import android.view.Surface;
import android.view.WindowManager;

import java.io.File;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Records H.264 video (no audio) from one camera for N seconds, logging to
 * logcat tag DohaRec. Extras: seconds (int, default 60), size ("WxH",
 * default 1920x1080), fps (int, default 30), camera (id string, default 0).
 * Stop early: am broadcast -a org.doha.videorecorder.STOP -p org.doha.videorecorder
 */
public class RecordActivity extends Activity {
    static final String TAG = "DohaRec";
    static final String ACTION_STOP = "org.doha.videorecorder.STOP";

    private HandlerThread thread;
    private Handler bg;
    private Handler main;
    private volatile CameraDevice camera;
    private volatile CameraCaptureSession session;
    private volatile MediaRecorder recorder;
    private File outFile;
    private int seconds = 60;
    private volatile long startMs;
    private volatile boolean recording;
    private volatile boolean stopped;
    private final Object lock = new Object();
    private final AtomicInteger frames = new AtomicInteger();
    private Size size;
    private int fps;
    private String camId;

    private final BroadcastReceiver stopRx = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) {
            Log.i(TAG, "stop broadcast received");
            main.post(() -> stopAndFinish("stop broadcast"));
        }
    };

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        main = new Handler(getMainLooper());
        thread = new HandlerThread("rec");
        thread.start();
        bg = new Handler(thread.getLooper());
        registerReceiver(stopRx, new IntentFilter(ACTION_STOP), Context.RECEIVER_EXPORTED);
        Intent in = getIntent();
        seconds = in.getIntExtra("seconds", 60);
        String sz = in.getStringExtra("size");
        fps = in.getIntExtra("fps", 30);
        camId = in.getStringExtra("camera");
        if (camId == null) camId = "0";
        Log.i(TAG, "request: seconds=" + seconds + " size=" + (sz == null ? "1920x1080" : sz)
                + " fps=" + fps + " camera=" + camId);
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            Log.e(TAG, "FAIL: CAMERA permission not granted (pm grant org.doha.videorecorder android.permission.CAMERA)");
            finish();
            return;
        }
        try {
            start(sz == null ? "1920x1080" : sz);
        } catch (Exception e) {
            Log.e(TAG, "FAIL: setup: " + e, e);
            stopAndFinish("setup error");
        }
    }

    private void start(String wanted) throws Exception {
        CameraManager cm = getSystemService(CameraManager.class);
        String[] ids = cm.getCameraIdList();
        StringBuilder sb = new StringBuilder("camera ids:");
        for (String id : ids) sb.append(' ').append(id);
        Log.i(TAG, sb.toString());
        String use = null;
        for (String id : ids) if (id.equals(camId)) use = id;
        if (use == null) {
            for (String id : ids) {
                Integer f = cm.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING);
                if (f != null && f == CameraCharacteristics.LENS_FACING_BACK) { use = id; break; }
            }
            if (use == null) throw new IllegalStateException("no camera " + camId + " and no back camera");
            Log.w(TAG, "fallback: camera " + camId + " not listed, using back camera " + use);
        }
        camId = use;
        CameraCharacteristics cc = cm.getCameraCharacteristics(camId);
        StreamConfigurationMap map = cc.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
        size = pickSize(map.getOutputSizes(MediaRecorder.class), wanted);
        Range<Integer> range = pickRange(cc.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES));
        Log.i(TAG, "using camera " + camId + " " + size + " fps range " + range);

        File dir = getExternalFilesDir(null);
        if (dir == null) dir = getFilesDir();
        String ts = new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(new Date());
        outFile = new File(dir, "rec-" + ts + "-" + size.getWidth() + "x" + size.getHeight()
                + "-" + range.getUpper() + "fps.mp4");

        recorder = new MediaRecorder(this);
        recorder.setVideoSource(MediaRecorder.VideoSource.SURFACE);
        recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
        recorder.setOutputFile(outFile.getAbsolutePath());
        recorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264);
        recorder.setVideoSize(size.getWidth(), size.getHeight());
        recorder.setVideoFrameRate(range.getUpper());
        recorder.setVideoEncodingBitRate(Math.max(2_000_000,
                (int) Math.min(20_000_000L, (long) size.getWidth() * size.getHeight() * range.getUpper() / 5)));
        Integer so = cc.get(CameraCharacteristics.SENSOR_ORIENTATION);
        recorder.setOrientationHint(so == null ? 0 : so);
        recorder.prepare();

        final Range<Integer> fpsRange = range;
        cm.openCamera(camId, new CameraDevice.StateCallback() {
            @Override public void onOpened(CameraDevice d) {
                synchronized (lock) {
                    // stopAndFinish may have run before the camera opened: don't keep it open.
                    if (stopped) { d.close(); return; }
                    camera = d;
                }
                try { createSession(fpsRange); }
                catch (Exception e) { Log.e(TAG, "FAIL: session: " + e, e); main.post(() -> stopAndFinish("session error")); }
            }
            @Override public void onDisconnected(CameraDevice d) {
                Log.e(TAG, "FAIL: camera disconnected");
                main.post(() -> stopAndFinish("camera disconnected"));
            }
            @Override public void onError(CameraDevice d, int err) {
                Log.e(TAG, "FAIL: camera error " + err);
                main.post(() -> stopAndFinish("camera error " + err));
            }
        }, bg);
    }

    private Size pickSize(Size[] sizes, String wanted) {
        int w = 1920, h = 1080;
        try {
            String[] p = wanted.split("x");
            w = Integer.parseInt(p[0]); h = Integer.parseInt(p[1]);
        } catch (Exception e) {
            Log.w(TAG, "fallback: bad size '" + wanted + "', using 1920x1080");
        }
        StringBuilder sb = new StringBuilder("recorder sizes:");
        for (Size s : sizes) {
            sb.append(' ').append(s);
            if (s.getWidth() == w && s.getHeight() == h) { Log.i(TAG, sb.toString()); return s; }
        }
        Log.i(TAG, sb.toString());
        Size best = null;
        for (Size s : sizes) {
            if ((long) s.getWidth() * s.getHeight() > (long) w * h) continue;
            if (best == null || (long) s.getWidth() * s.getHeight() > (long) best.getWidth() * best.getHeight()) best = s;
        }
        if (best == null) best = sizes[sizes.length - 1];
        Log.w(TAG, "fallback: " + w + "x" + h + " not offered for MediaRecorder, using " + best);
        return best;
    }

    private Range<Integer> pickRange(Range<Integer>[] ranges) {
        StringBuilder sb = new StringBuilder("fps ranges:");
        for (Range<Integer> r : ranges) sb.append(' ').append(r);
        Log.i(TAG, sb.toString());
        Range<Integer> best = null;
        for (Range<Integer> r : ranges) {
            if (r.getUpper() != fps) continue;
            if (best == null || r.getLower() > best.getLower()) best = r;   // fixed range preferred
        }
        if (best != null) return best;
        for (Range<Integer> r : ranges) {
            if (best == null || Math.abs(r.getUpper() - fps) < Math.abs(best.getUpper() - fps)
                    || (Math.abs(r.getUpper() - fps) == Math.abs(best.getUpper() - fps) && r.getLower() > best.getLower()))
                best = r;
        }
        Log.w(TAG, "fallback: no fps range with upper " + fps + ", using " + best);
        return best;
    }

    private void createSession(Range<Integer> range) throws CameraAccessException {
        List<Surface> surfaces = new ArrayList<>();
        surfaces.add(recorder.getSurface());
        // No preview stream: the activity has no UI. Add one with a dummy
        // SurfaceTexture only if a HAL needs it (not needed so far).
        final CaptureRequest.Builder rb = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD);
        rb.addTarget(recorder.getSurface());
        rb.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, range);
        camera.createCaptureSession(surfaces, new CameraCaptureSession.StateCallback() {
            @Override public void onConfigured(CameraCaptureSession s) {
                synchronized (lock) {
                    if (stopped) { s.close(); return; }
                    session = s;
                }
                try {
                    startMs = SystemClock.elapsedRealtime();
                    s.setRepeatingRequest(rb.build(), new CameraCaptureSession.CaptureCallback() {
                        @Override public void onCaptureStarted(CameraCaptureSession ses, CaptureRequest r, long ts, long fn) {
                            if (frames.incrementAndGet() == 1)
                                Log.i(TAG, "first frame after " + (SystemClock.elapsedRealtime() - startMs) + " ms");
                        }
                        @Override public void onCaptureFailed(CameraCaptureSession ses, CaptureRequest r,
                                android.hardware.camera2.CaptureFailure f) {
                            Log.w(TAG, "capture failed, frame " + f.getFrameNumber() + " reason " + f.getReason());
                        }
                    }, bg);
                    recorder.start();
                    recording = true;
                    Log.i(TAG, "START " + outFile + " for " + seconds + " s");
                    main.post(progress);
                } catch (Exception e) {
                    Log.e(TAG, "FAIL: start: " + e, e);
                    main.post(() -> stopAndFinish("start error"));
                }
            }
            @Override public void onConfigureFailed(CameraCaptureSession s) {
                Log.e(TAG, "FAIL: session configure failed (" + size + ", " + range + ")");
                main.post(() -> stopAndFinish("configure failed"));
            }
        }, bg);
    }

    private final Runnable progress = new Runnable() {
        @Override public void run() {
            if (stopped) return;
            long el = (SystemClock.elapsedRealtime() - startMs) / 1000;
            if (el >= seconds) { stopAndFinish("time up"); return; }
            if (el > 0 && el % 60 == 0)
                Log.i(TAG, "progress " + el + " s, frames " + frames.get() + ", bytes " + outFile.length());
            long next = Math.min(1000, Math.max(50, (seconds * 1000L) - (SystemClock.elapsedRealtime() - startMs)));
            main.postDelayed(this, Math.min(next, 1000));
        }
    };

    private void stopAndFinish(String why) {
        synchronized (lock) {
            if (stopped) return;
            stopped = true;
        }
        main.removeCallbacks(progress);
        boolean ok = false;
        long el = startMs == 0 ? 0 : SystemClock.elapsedRealtime() - startMs;
        Log.i(TAG, "STOP (" + why + ") after " + el + " ms, frames " + frames.get());
        try { if (session != null) { session.stopRepeating(); session.abortCaptures(); } } catch (Exception e) { Log.w(TAG, "stopRepeating: " + e); }
        if (recorder != null) {
            try { if (recording) { recorder.stop(); ok = true; } }
            catch (Exception e) { Log.e(TAG, "FAIL: recorder.stop: " + e); }
            recorder.release();
            recorder = null;
        }
        try { if (session != null) session.close(); } catch (Exception e) { }
        try { if (camera != null) camera.close(); } catch (Exception e) { }
        if (outFile != null)
            Log.i(TAG, "FILE " + outFile + " bytes " + outFile.length() + (ok ? "" : " (not finalized)"));
        Log.i(TAG, ok ? "DONE ok" : "DONE failed");
        finish();
    }

    @Override protected void onPause() {
        // Backgrounding must end the recording cleanly, not show up as a camera error.
        if (!stopped) {
            Log.i(TAG, "stopped: activity paused");
            stopAndFinish("activity paused");
        }
        super.onPause();
    }

    @Override protected void onDestroy() {
        try { unregisterReceiver(stopRx); } catch (Exception e) { }
        if (!stopped) stopAndFinish("destroyed");
        if (thread != null) thread.quitSafely();
        super.onDestroy();
    }
}
