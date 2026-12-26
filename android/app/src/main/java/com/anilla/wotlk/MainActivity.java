package com.anilla.wotlk;

import android.Manifest;
import android.content.ComponentName;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.provider.Settings;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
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

    private static final int VOICE_STATUS_INFO = 0;
    private static final int VOICE_STATUS_ERROR = 1;
    private static final int VOICE_STATUS_FALLBACK_IME = 2;

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private SpeechRecognizer speechRecognizer;
    private boolean voiceListening = false;
    private boolean voiceReadyFired = false;
    private boolean voiceIntentInFlight = false;
    private boolean inlineRecognizerBroken = false;
    private int lastInlineVoiceError = 0;
    private long voiceIntentStartedAtMs = 0L;
    private String lastPartialVoiceText = "";
    private Runnable voiceWatchdogRunnable = null;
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

    private static native void nativeOnVoiceStatus(int kind, String message);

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
        // 玩家从系统设置开启「小爱语音引擎」麦克风权限后切回游戏时，自动解除熔断以便无需重启即可重试
        if (!voiceIntentInFlight && inlineRecognizerBroken) {
            inlineRecognizerBroken = false;
            lastInlineVoiceError = 0;
        }
    }

    @Override
    protected void onPause() {
        if (!voiceIntentInFlight) {
            stopVoiceRecognitionInternal();
        }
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
        // 优先登记调用本方法的 Rust 主线程 TID，仅聚焦关键路径线程（主线程 + 渲染线程），
        // 不再混入 4 个低负载 Compute Task Pool 线程，避免稀释 HyperOS 对主线程冲超大核的提频权重。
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
                }
            }
        }
        ArrayList<Integer> merged = new ArrayList<>(4);
        for (Integer t : primary) {
            if (merged.size() >= 4) break;
            merged.add(t);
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
     * Starts native speech-to-text with automatic 3-tier fallback:
     * 1) Inline SpeechRecognizer (zero keyboard, normalized zh-CN + EXTRA_CALLING_PACKAGE + watchdog);
     * 2) System ACTION_RECOGNIZE_SPEECH activity (e.g. Xiaomi AsrActivity / Google Voice);
     * 3) Graceful fallback to chat EditBox + IME voice mic with clear in-game toast.
     */
    public void startVoiceInput() {
        runOnUiThread(() -> {
            if (voiceIntentInFlight) {
                return;
            }
            if (voiceListening) {
                stopVoiceRecognitionInternal();
                return;
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                    != PackageManager.PERMISSION_GRANTED) {
                appendVoiceLog("requesting RECORD_AUDIO permission");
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

    private String resolveSpeechLanguageTag() {
        Locale loc = Locale.getDefault();
        String lang = loc.getLanguage();
        String country = loc.getCountry();
        // 国内语音引擎（小米小爱/讯飞/百度）常拒绝 BCP-47 的 "zh-Hans-CN"，统一规范为 "zh-CN" / "zh-TW"
        if ("zh".equalsIgnoreCase(lang)) {
            if ("TW".equalsIgnoreCase(country) || "HK".equalsIgnoreCase(country) || "MO".equalsIgnoreCase(country)) {
                return "zh-TW";
            }
            return "zh-CN";
        }
        if (lang != null && !lang.isEmpty() && country != null && !country.isEmpty()) {
            return lang + "-" + country;
        }
        return "zh-CN";
    }

    private Intent buildSpeechRecognizerIntent(boolean forActivity) {
        String langTag = resolveSpeechLanguageTag();
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
        );
        intent.putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, getPackageName());
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, langTag);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, langTag);
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3);
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, !forActivity);
        if (forActivity) {
            intent.putExtra(RecognizerIntent.EXTRA_PROMPT, "请说话（识别完成后自动发送到聊天频道）");
        }
        return intent;
    }

    private void cancelVoiceWatchdog() {
        if (voiceWatchdogRunnable != null) {
            mainHandler.removeCallbacks(voiceWatchdogRunnable);
            voiceWatchdogRunnable = null;
        }
    }

    private void beginVoiceRecognition() {
        cancelVoiceWatchdog();
        lastPartialVoiceText = "";
        voiceReadyFired = false;

        boolean inlineAvail = !inlineRecognizerBroken && SpeechRecognizer.isRecognitionAvailable(this);
        if (inlineAvail) {
            try {
                // 每次重新创建或确保干净实例，避免部分 ROM 在上一次出错后永久卡在 ERROR_RECOGNIZER_BUSY(8)
                destroySpeechRecognizer();
                speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this);
                if (speechRecognizer != null) {
                    speechRecognizer.setRecognitionListener(new RecognitionListener() {
                        @Override
                        public void onReadyForSpeech(Bundle params) {
                            cancelVoiceWatchdog();
                            voiceReadyFired = true;
                            setVoiceListening(true);
                            appendVoiceLog("inline onReadyForSpeech");
                            safeNotifyVoiceStatus(VOICE_STATUS_INFO, "正在聆听语音，请说话…（再点喇叭结束）");
                        }

                        @Override
                        public void onBeginningOfSpeech() {
                            cancelVoiceWatchdog();
                            voiceReadyFired = true;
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
                            cancelVoiceWatchdog();
                            boolean wasReady = voiceReadyFired;
                            String partial = lastPartialVoiceText;
                            lastPartialVoiceText = "";
                            appendVoiceLog("inline onError code=" + error + " wasReady=" + wasReady + " partialLen=" + partial.length());
                            setVoiceListening(false);
                            destroySpeechRecognizer();

                            // 若部分国产引擎已吐出中间识别文本但收尾报 NO_MATCH/TIMEOUT，直接抢救提交该文本
                            if (!partial.isEmpty()
                                    && (error == SpeechRecognizer.ERROR_NO_MATCH
                                    || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT)) {
                                safeNotifyVoiceResult(partial);
                                return;
                            }

                            // 仅在真正就绪并等待说话后的静默/未匹配时提示重试；其余服务/权限/客户端/语言错误一律自动切到系统语音 Activity
                            boolean genuineSilence = wasReady
                                    && (error == SpeechRecognizer.ERROR_NO_MATCH
                                    || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT);
                            if (genuineSilence) {
                                safeNotifyVoiceStatus(VOICE_STATUS_ERROR, "未识别到语音，请靠近麦克风重试");
                                return;
                            }

                            inlineRecognizerBroken = true;
                            lastInlineVoiceError = error;

                            // 关键修复：若本应用已拥有麦克风权限但系统 SpeechRecognizer 仍报 ERROR_INSUFFICIENT_PERMISSIONS(9)，
                            // 说明系统默认语音引擎自身（如小米小爱语音引擎）未开启麦克风权限。
                            // 若 ACTION_RECOGNIZE_SPEECH 指向同一个包，拉起 Activity 只会再次弹出系统报错框，直接切输入法兜底并给出明确指引！
                            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS
                                    && isSpeechActivitySameAsDefaultService()) {
                                appendVoiceLog("inline error=9 and activity shares same speech pkg -> direct IME fallback");
                                safeNotifyVoiceStatus(
                                        VOICE_STATUS_FALLBACK_IME,
                                        "系统语音引擎未开麦克风权限（请在手机设置开启）；已打开输入框，可点键盘麦克风语音输入"
                                );
                                return;
                            }

                            launchVoiceActivityFallback("inline error=" + error);
                        }

                        @Override
                        public void onResults(Bundle results) {
                            cancelVoiceWatchdog();
                            setVoiceListening(false);
                            String picked = extractBestSpeechText(results, SpeechRecognizer.RESULTS_RECOGNITION);
                            if (picked.isEmpty()) {
                                picked = lastPartialVoiceText;
                            }
                            lastPartialVoiceText = "";
                            appendVoiceLog("inline onResults len=" + picked.length());
                            destroySpeechRecognizer();
                            if (!picked.isEmpty()) {
                                safeNotifyVoiceResult(picked);
                            } else {
                                safeNotifyVoiceStatus(VOICE_STATUS_ERROR, "未识别到有效语音内容");
                            }
                        }

                        @Override
                        public void onPartialResults(Bundle partialResults) {
                            String partial = extractBestSpeechText(partialResults, SpeechRecognizer.RESULTS_RECOGNITION);
                            if (!partial.isEmpty()) {
                                lastPartialVoiceText = partial;
                            }
                        }

                        @Override
                        public void onEvent(int eventType, Bundle params) {
                        }
                    });

                    Intent inlineIntent = buildSpeechRecognizerIntent(false);
                    setVoiceListening(true);
                    appendVoiceLog("starting inline SpeechRecognizer lang=" + resolveSpeechLanguageTag());
                    speechRecognizer.startListening(inlineIntent);

                    // 2.5s 看门狗：若小米/国产 ROM 静默挂起既不触发 onReadyForSpeech 也不报 onError，自动切系统语音 Activity
                    voiceWatchdogRunnable = () -> {
                        if (!voiceReadyFired && voiceListening && !voiceIntentInFlight) {
                            appendVoiceLog("inline watchdog timeout (2500ms) -> falling back to activity");
                            inlineRecognizerBroken = true;
                            destroySpeechRecognizer();
                            launchVoiceActivityFallback("inline watchdog timeout");
                        }
                    };
                    mainHandler.postDelayed(voiceWatchdogRunnable, 2500L);
                    return;
                }
            } catch (Throwable t) {
                appendVoiceLog("inline SpeechRecognizer threw: " + t.getMessage());
                inlineRecognizerBroken = true;
                destroySpeechRecognizer();
            }
        }

        launchVoiceActivityFallback(inlineRecognizerBroken ? "inline marked broken" : "inline unavailable");
    }

    private void launchVoiceActivityFallback(String reason) {
        Intent activityIntent = buildSpeechRecognizerIntent(true);
        if (activityIntent.resolveActivity(getPackageManager()) != null) {
            try {
                appendVoiceLog("launching ACTION_RECOGNIZE_SPEECH activity (" + reason + ")");
                voiceIntentInFlight = true;
                voiceIntentStartedAtMs = SystemClock.uptimeMillis();
                setVoiceListening(true);
                startActivityForResult(activityIntent, REQ_VOICE_INTENT);
                return;
            } catch (Throwable t) {
                appendVoiceLog("ACTION_RECOGNIZE_SPEECH launch failed: " + t.getMessage());
                voiceIntentInFlight = false;
                setVoiceListening(false);
            }
        } else {
            appendVoiceLog("no ACTION_RECOGNIZE_SPEECH activity resolved (" + reason + ")");
        }

        // 第 3 层兜底：无可用系统语音服务时，不再静默失效，直接提示并弹起输入框供玩家使用输入法自带语音麦克风
        setVoiceListening(false);
        safeNotifyVoiceStatus(
                VOICE_STATUS_FALLBACK_IME,
                "系统语音识别不可用，已为您打开输入框（可点键盘麦克风语音输入）"
        );
    }

    private boolean isSpeechActivitySameAsDefaultService() {
        try {
            String defSvc = Settings.Secure.getString(getContentResolver(), "voice_recognition_service");
            String svcPkg = null;
            if (defSvc != null && !defSvc.isEmpty()) {
                ComponentName cn = ComponentName.unflattenFromString(defSvc);
                if (cn != null) {
                    svcPkg = cn.getPackageName();
                }
            }
            if (svcPkg == null || svcPkg.isEmpty()) {
                return false;
            }
            Intent actIntent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
            ResolveInfo ri = getPackageManager().resolveActivity(actIntent, PackageManager.MATCH_DEFAULT_ONLY);
            if (ri != null && ri.activityInfo != null) {
                return svcPkg.equals(ri.activityInfo.packageName);
            }
        } catch (Throwable ignored) {
        }
        return false;
    }

    private static String extractBestSpeechText(Bundle bundle, String key) {
        if (bundle == null) {
            return "";
        }
        ArrayList<String> matches = bundle.getStringArrayList(key);
        if (matches == null) {
            return "";
        }
        for (String s : matches) {
            if (s != null) {
                String trimmed = s.trim();
                if (!trimmed.isEmpty()) {
                    return trimmed;
                }
            }
        }
        return "";
    }

    private void appendVoiceLog(String msg) {
        Log.i(TAG, "voice: " + msg);
        try {
            File root = getExternalFilesDir(null);
            if (root == null) {
                root = getFilesDir();
            }
            File bootLog = new File(new File(root, "benilla-config"), "android-boot.log");
            try (FileWriter fw = new FileWriter(bootLog, true)) {
                fw.write("java-voice: " + msg + "\n");
            }
        } catch (Throwable ignored) {
        }
    }

    private void stopVoiceRecognitionInternal() {
        cancelVoiceWatchdog();
        if (speechRecognizer != null && voiceListening) {
            try {
                speechRecognizer.stopListening();
            } catch (Throwable ignored) {
            }
        }
        setVoiceListening(false);
    }

    private void destroySpeechRecognizer() {
        cancelVoiceWatchdog();
        if (speechRecognizer != null) {
            try {
                speechRecognizer.cancel();
            } catch (Throwable ignored) {
            }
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

    private void safeNotifyVoiceStatus(int kind, String message) {
        try {
            nativeOnVoiceStatus(kind, message);
        } catch (Throwable t) {
            Log.w(TAG, "nativeOnVoiceStatus failed: " + t.getMessage());
        }
    }

    @Override
    public void onRequestPermissionsResult(
            int requestCode,
            @NonNull String[] permissions,
            @NonNull int[] grantResults
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_RECORD_AUDIO) {
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                appendVoiceLog("RECORD_AUDIO granted -> starting voice");
                beginVoiceRecognition();
            } else {
                appendVoiceLog("RECORD_AUDIO denied by user");
                safeNotifyVoiceStatus(VOICE_STATUS_ERROR, "未授予麦克风权限，无法使用语音输入");
            }
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQ_VOICE_INTENT) {
            long elapsedMs = SystemClock.uptimeMillis() - voiceIntentStartedAtMs;
            voiceIntentInFlight = false;
            setVoiceListening(false);
            if (resultCode == RESULT_OK && data != null) {
                ArrayList<String> matches =
                        data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
                String picked = "";
                if (matches != null) {
                    for (String s : matches) {
                        if (s != null && !s.trim().isEmpty()) {
                            picked = s.trim();
                            break;
                        }
                    }
                }
                appendVoiceLog("activity result OK elapsedMs=" + elapsedMs + " len=" + picked.length());
                if (!picked.isEmpty()) {
                    safeNotifyVoiceResult(picked);
                } else {
                    safeNotifyVoiceStatus(VOICE_STATUS_ERROR, "未识别到有效语音内容");
                }
            } else {
                appendVoiceLog("activity result=" + resultCode + " elapsedMs=" + elapsedMs + " lastInlineErr=" + lastInlineVoiceError);
                // Android RecognizerIntent 正数 resultCode 为显式错误码（1=NO_MATCH, 2=CLIENT_ERROR, 3=SERVER, 4=NETWORK, 5=AUDIO）
                if (resultCode == RecognizerIntent.RESULT_NO_MATCH) {
                    safeNotifyVoiceStatus(VOICE_STATUS_ERROR, "未识别到语音，请靠近麦克风重试");
                } else if (resultCode > 0 || elapsedMs < 600L) {
                    String hint = (lastInlineVoiceError == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS
                            || resultCode == RecognizerIntent.RESULT_CLIENT_ERROR
                            || resultCode == RecognizerIntent.RESULT_AUDIO_ERROR)
                            ? "系统语音引擎未开麦克风权限（请在手机设置开启）；已打开输入框，可点键盘麦克风语音输入"
                            : "系统语音识别异常，已为您打开输入框（可点键盘麦克风语音输入）";
                    safeNotifyVoiceStatus(VOICE_STATUS_FALLBACK_IME, hint);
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
