package com.anilla.wotlk;

import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import android.view.View;
import android.view.WindowManager;

import androidx.core.content.ContextCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;

import com.google.androidgamesdk.GameActivity;

import java.io.File;
import java.io.FileWriter;
import java.io.IOException;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

public class MainActivity extends GameActivity {
    private static final String TAG = "aNillaMainActivity";

    static {
        // Explicitly load libc++_shared first so Bevy/Oboe/GameActivity symbols resolve on all ROMs.
        System.loadLibrary("c++_shared");
        System.loadLibrary("anilla_android");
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
    }

    @Override
    protected void onResume() {
        super.onResume();
        stopKeepAliveService();
        hideSystemUi();
    }

    @Override
    protected void onPause() {
        if (!isFinishing() && !isChangingConfigurations()) {
            startKeepAliveService();
        }
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        stopKeepAliveService();
        super.onDestroy();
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
