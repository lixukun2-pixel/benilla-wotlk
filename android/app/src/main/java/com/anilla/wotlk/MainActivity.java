package com.anilla.wotlk;

import android.Manifest;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Bundle;
import android.os.PerformanceHintManager;
import android.os.Process;
import android.os.SystemClock;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.text.InputType;
import android.util.Log;
import android.view.KeyEvent;
import android.view.View;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;

import androidx.annotation.NonNull;
import androidx.core.app.ActivityCompat;
import androidx.core.content.ContextCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;

import com.google.androidgamesdk.GameActivity;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.FileWriter;
import java.io.IOException;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Date;
import java.util.LinkedHashSet;
import java.util.Locale;

public class MainActivity extends GameActivity {
    private static final String TAG = "aNillaMainActivity";
    private static final int REQ_RECORD_AUDIO = 4101;
    private static final int REQ_VOICE_INTENT = 4102;

    private SpeechRecognizer speechRecognizer;
    private boolean voiceListening = false;
    private long lastSoftEnterUptimeMs = 0L;
    private boolean softKeyboardWasVisible = false;
    // 存储为 Object 以避免 API 26–30 ART 类校验器提前解析 API 31 的 PerformanceHintManager.Session
    private volatile Object adpfSession;
    private long adpfTargetDurationNs = 16_166_666L;

    static {
        // Explicitly load libc++_shared first so Bevy/Oboe/GameActivity symbols resolve on all ROMs.
        System.loadLibrary("c++_shared");
        System.loadLibrary("anilla_android");
    }

    private static native void nativeOnVoiceState(boolean listening);

    private static native void nativeOnVoiceResult(String text);

    private static native void nativeOnSoftEnter();

    private static native void nativeOnSoftKeyboardHidden();

    private void triggerSoftEnterDedup() {
        long now = SystemClock.uptimeMillis();
        if (now - lastSoftEnterUptimeMs < 120L) {
            return;
        }
        lastSoftEnterUptimeMs = now;
        try {
            nativeOnSoftEnter();
        } catch (Throwable ignored) {
        }
    }

    @Override
    public void onEditorAction(int actionCode) {
        super.onEditorAction(actionCode);
        triggerSoftEnterDedup();
    }

    @Override
    public void onSoftwareKeyboardVisibilityChanged(boolean visible) {
        super.onSoftwareKeyboardVisibilityChanged(visible);
        if (softKeyboardWasVisible && !visible) {
            try {
                nativeOnSoftKeyboardHidden();
            } catch (Throwable ignored) {
            }
        }
        softKeyboardWasVisible = visible;
    }

    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        if (event != null
                && (event.getKeyCode() == KeyEvent.KEYCODE_ENTER
                || event.getKeyCode() == KeyEvent.KEYCODE_NUMPAD_ENTER)) {
            if (event.getAction() == KeyEvent.ACTION_DOWN) {
                triggerSoftEnterDedup();
            }
            return true;
        }
        return super.dispatchKeyEvent(event);
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        // Ensure external app directories exist BEFORE GameActivity_onCreate reads externalDataPath.
        prepareExternalFolders();

        WindowCompat.setDecorFitsSystemWindows(getWindow(), false);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            WindowManager.LayoutParams lp = getWindow().getAttributes();
            lp.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
            getWindow().setAttributes(lp);
        }
        hideSystemUi();

        super.onCreate(savedInstanceState);

        // 配置 GameTextInput 为单行发送模式，禁用横屏全屏白底输入框并让软键盘右下角明确回调 onEditorAction。
        try {
            setImeEditorInfoFields(
                    InputType.TYPE_CLASS_TEXT,
                    EditorInfo.IME_ACTION_SEND,
                    EditorInfo.IME_FLAG_NO_FULLSCREEN
                            | EditorInfo.IME_FLAG_NO_EXTRACT_UI
                            | EditorInfo.IME_ACTION_SEND
            );
        } catch (Throwable ignored) {
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        stopKeepAliveService();
        hideSystemUi();
    }

    @Override
    protected void onPause() {
        stopVoiceRecognitionInternal();
        if (!isFinishing() && !isChangingConfigurations()) {
            startKeepAliveService();
        }
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        closeAdpfSession();
        destroySpeechRecognizer();
        stopKeepAliveService();
        super.onDestroy();
    }

    /**
     * 采集本进程关键游戏线程 TID（调用方 android_main 主线程 + 渲染线程 + Bevy Compute Task Pool），
     * 注册到 Android 12+ 原生 ADPF PerformanceHintManager，驱动高通 WALT / HyperOS 按帧预算自动提频，
     * 避免超大核被节能策略锁死在 ~900 MHz。
     *
     * @return 成功注册的线程数量；0 表示设备不支持或创建失败。
     */
    public int startAdpfSession(long targetDurationNs) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return 0;
        }
        try {
            closeAdpfSession();
            PerformanceHintManager mgr = getSystemService(PerformanceHintManager.class);
            if (mgr == null) {
                return 0;
            }
            int[] tids = collectAdpfThreadIds();
            if (tids.length == 0) {
                return 0;
            }
            long target = Math.max(4_000_000L, Math.min(targetDurationNs, 100_000_000L));
            adpfTargetDurationNs = target;
            PerformanceHintManager.Session session = mgr.createHintSession(tids, target);
            if (session != null) {
                adpfSession = session;
                Log.i(TAG, "ADPF hint session started: tids=" + Arrays.toString(tids) + " targetNs=" + target);
                return tids.length;
            }
        } catch (Throwable t) {
            Log.w(TAG, "ADPF hint session unavailable: " + t.getMessage());
        }
        return 0;
    }

    /**
     * 由 Rust 每帧完成有效 CPU 工作后调用，上报实际帧耗时（纳秒，不含 fps_limit 睡眠）。
     */
    public void reportAdpfWorkDuration(long actualDurationNs) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || actualDurationNs <= 0L) {
            return;
        }
        Object raw = adpfSession;
        if (raw == null) {
            return;
        }
        try {
            ((PerformanceHintManager.Session) raw).reportActualWorkDuration(actualDurationNs);
        } catch (Throwable ignored) {
        }
    }

    /**
     * 当玩家在画质面板切换目标帧率上限时，动态同步 ADPF 目标帧时长（纳秒）。
     */
    public void updateAdpfTargetDuration(long targetDurationNs) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || targetDurationNs <= 0L) {
            return;
        }
        Object raw = adpfSession;
        if (raw == null) {
            return;
        }
        long target = Math.max(4_000_000L, Math.min(targetDurationNs, 100_000_000L));
        if (target == adpfTargetDurationNs) {
            return;
        }
        try {
            adpfTargetDurationNs = target;
            ((PerformanceHintManager.Session) raw).updateTargetWorkDuration(target);
        } catch (Throwable ignored) {
        }
    }

    private void closeAdpfSession() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return;
        }
        Object raw = adpfSession;
        adpfSession = null;
        if (raw != null) {
            try {
                ((PerformanceHintManager.Session) raw).close();
            } catch (Throwable ignored) {
            }
        }
    }

    private int[] collectAdpfThreadIds() {
        LinkedHashSet<Integer> primary = new LinkedHashSet<>();
        LinkedHashSet<Integer> workers = new LinkedHashSet<>();
        // 优先登记调用本方法的 Rust 主线程 TID
        int callerTid = Process.myTid();
        if (callerTid > 0) {
            primary.add(callerTid);
        }
        File taskDir = new File("/proc/self/task");
        File[] entries = taskDir.listFiles();
        if (entries != null) {
            for (File entry : entries) {
                int tid;
                try {
                    tid = Integer.parseInt(entry.getName());
                } catch (NumberFormatException ignored) {
                    continue;
                }
                if (tid <= 0) {
                    continue;
                }
                String comm = readFirstLine(new File(entry, "comm"));
                if (comm == null) {
                    continue;
                }
                if (comm.startsWith("android_main")) {
                    primary.add(tid);
                } else if (comm.startsWith("Compute Task")) {
                    workers.add(tid);
                }
            }
        }
        ArrayList<Integer> merged = new ArrayList<>(8);
        for (Integer t : primary) {
            if (merged.size() >= 8) break;
            merged.add(t);
        }
        for (Integer t : workers) {
            if (merged.size() >= 8) break;
            if (!primary.contains(t)) {
                merged.add(t);
            }
        }
        int[] out = new int[merged.size()];
        for (int i = 0; i < merged.size(); i++) {
            out[i] = merged.get(i);
        }
        return out;
    }

    private static String readFirstLine(File file) {
        try (BufferedReader br = new BufferedReader(new FileReader(file))) {
            String line = br.readLine();
            return line != null ? line.trim() : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    /**
     * Called from Rust via JNI when the top performance monitor is enabled.
     * Returns "powerMw|tempX10|levelPct" using standard Android BatteryManager APIs (no special permissions).
     */
    public String samplePowerStats() {
        try {
            long powerMw = -1L;
            int tempX10 = -1;
            int levelPct = -1;

            Intent battery = registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
            int voltageMv = 0;
            if (battery != null) {
                voltageMv = battery.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0);
                tempX10 = battery.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, -1);
                int level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
                int scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
                if (level >= 0 && scale > 0) {
                    levelPct = (level * 100) / scale;
                }
            }

            BatteryManager bm = (BatteryManager) getSystemService(BATTERY_SERVICE);
            if (bm != null && voltageMv > 0) {
                long rawCurr = bm.getLongProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW);
                if (rawCurr == Long.MIN_VALUE || rawCurr == 0L) {
                    rawCurr = bm.getLongProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_AVERAGE);
                }
                if (rawCurr != Long.MIN_VALUE && rawCurr != 0L) {
                    double absCurr = Math.abs((double) rawCurr);
                    // Android 规范返回微安 (µA)，少数旧 ROM 返回毫安 (mA)，按量级自动归一为安培 (A)。
                    double amps = absCurr > 10000.0 ? (absCurr / 1_000_000.0) : (absCurr / 1_000.0);
                    double volts = (double) voltageMv / 1_000.0;
                    double mw = amps * volts * 1_000.0;
                    if (mw >= 50.0 && mw <= 60_000.0) {
                        powerMw = Math.round(mw);
                    }
                }
            }

            return powerMw + "|" + tempX10 + "|" + levelPct;
        } catch (Throwable t) {
            return "-1|-1|-1";
        }
    }

    /**
     * Called from Rust via JNI when the player taps the chat speaker button.
     * Starts native speech-to-text directly without bringing up the soft keyboard.
     */
    public void startVoiceInput() {
        runOnUiThread(() -> {
            if (voiceListening) {
                stopVoiceRecognitionInternal();
                return;
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                    != PackageManager.PERMISSION_GRANTED) {
                ActivityCompat.requestPermissions(
                        this,
                        new String[]{Manifest.permission.RECORD_AUDIO},
                        REQ_RECORD_AUDIO
                );
                return;
            }
            beginVoiceRecognition();
        });
    }

    private void beginVoiceRecognition() {
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
        );
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag());
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1);
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false);

        if (SpeechRecognizer.isRecognitionAvailable(this)) {
            try {
                if (speechRecognizer == null) {
                    speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this);
                    speechRecognizer.setRecognitionListener(new RecognitionListener() {
                        @Override
                        public void onReadyForSpeech(Bundle params) {
                            setVoiceListening(true);
                        }

                        @Override
                        public void onBeginningOfSpeech() {
                        }

                        @Override
                        public void onRmsChanged(float rmsdB) {
                        }

                        @Override
                        public void onBufferReceived(byte[] buffer) {
                        }

                        @Override
                        public void onEndOfSpeech() {
                            setVoiceListening(false);
                        }

                        @Override
                        public void onError(int error) {
                            Log.w(TAG, "SpeechRecognizer error code=" + error);
                            setVoiceListening(false);
                        }

                        @Override
                        public void onResults(Bundle results) {
                            setVoiceListening(false);
                            if (results == null) {
                                return;
                            }
                            ArrayList<String> matches =
                                    results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
                            if (matches != null && !matches.isEmpty()) {
                                String text = matches.get(0);
                                if (text != null && !text.trim().isEmpty()) {
                                    safeNotifyVoiceResult(text.trim());
                                }
                            }
                        }

                        @Override
                        public void onPartialResults(Bundle partialResults) {
                        }

                        @Override
                        public void onEvent(int eventType, Bundle params) {
                        }
                    });
                }
                setVoiceListening(true);
                speechRecognizer.startListening(intent);
                return;
            } catch (Throwable t) {
                Log.w(TAG, "Inline SpeechRecognizer failed, trying intent fallback: " + t.getMessage());
                setVoiceListening(false);
                destroySpeechRecognizer();
            }
        }

        // Fallback for ROMs without inline RecognitionService: system speech activity (still no IME).
        try {
            intent.putExtra(RecognizerIntent.EXTRA_PROMPT, "请说话（识别完将直接发送）");
            setVoiceListening(true);
            startActivityForResult(intent, REQ_VOICE_INTENT);
        } catch (Throwable t) {
            Log.w(TAG, "No Android speech recognition service installed: " + t.getMessage());
            setVoiceListening(false);
        }
    }

    private void stopVoiceRecognitionInternal() {
        if (speechRecognizer != null && voiceListening) {
            try {
                speechRecognizer.stopListening();
            } catch (Throwable ignored) {
            }
        }
        setVoiceListening(false);
    }

    private void destroySpeechRecognizer() {
        if (speechRecognizer != null) {
            try {
                speechRecognizer.destroy();
            } catch (Throwable ignored) {
            }
            speechRecognizer = null;
        }
        setVoiceListening(false);
    }

    private void setVoiceListening(boolean active) {
        if (voiceListening == active) {
            return;
        }
        voiceListening = active;
        try {
            nativeOnVoiceState(active);
        } catch (Throwable ignored) {
        }
    }

    private void safeNotifyVoiceResult(String text) {
        try {
            nativeOnVoiceResult(text);
        } catch (Throwable t) {
            Log.w(TAG, "nativeOnVoiceResult failed: " + t.getMessage());
        }
    }

    @Override
    public void onRequestPermissionsResult(
            int requestCode,
            @NonNull String[] permissions,
            @NonNull int[] grantResults
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_RECORD_AUDIO
                && grantResults.length > 0
                && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            beginVoiceRecognition();
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_VOICE_INTENT) {
            setVoiceListening(false);
            if (resultCode == RESULT_OK && data != null) {
                ArrayList<String> matches =
                        data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
                if (matches != null && !matches.isEmpty()) {
                    String text = matches.get(0);
                    if (text != null && !text.trim().isEmpty()) {
                        safeNotifyVoiceResult(text.trim());
                    }
                }
            }
        }
    }

    private void startKeepAliveService() {
        try {
            Intent intent = new Intent(this, KeepAliveService.class);
            ContextCompat.startForegroundService(this, intent);
        } catch (Throwable t) {
            Log.w(TAG, "KeepAliveService start skipped: " + t.getMessage());
        }
    }

    private void stopKeepAliveService() {
        try {
            stopService(new Intent(this, KeepAliveService.class));
        } catch (Throwable ignored) {
        }
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            hideSystemUi();
        }
    }

    private void prepareExternalFolders() {
        try {
            File root = getExternalFilesDir(null);
            if (root == null) {
                root = getFilesDir();
            }
            File wowDir = new File(root, "WoW");
            File configDir = new File(root, "benilla-config");
            wowDir.mkdirs();
            configDir.mkdirs();

            File bootLog = new File(configDir, "android-boot.log");
            String ts = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(new Date());
            try (FileWriter fw = new FileWriter(bootLog, true)) {
                fw.write("\n=== aNilla-WotLK Launch " + ts + " ===\n");
                fw.write("java: root=" + root.getAbsolutePath()
                        + " sdk=" + Build.VERSION.SDK_INT
                        + " device=" + Build.MANUFACTURER + " " + Build.MODEL + "\n");
            }
        } catch (IOException | SecurityException e) {
            Log.e(TAG, "Failed to initialize external directories", e);
        }
    }

    private void hideSystemUi() {
        View decorView = getWindow().getDecorView();
        WindowInsetsControllerCompat controller =
                WindowCompat.getInsetsController(getWindow(), decorView);
        if (controller != null) {
            controller.hide(WindowInsetsCompat.Type.systemBars());
            controller.setSystemBarsBehavior(
                    WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            );
        }
    }
}
