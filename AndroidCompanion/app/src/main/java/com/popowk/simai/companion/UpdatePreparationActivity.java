package com.popowk.simai.companion;

import android.app.Activity;
import android.app.KeyguardManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.WindowManager;
import android.widget.TextView;

/** Shell-only helper for an already-authorized update. The platform, not the
 * app, dismisses a non-secure keyguard. Never submit credentials or gestures. */
public final class UpdatePreparationActivity extends Activity {
    private boolean requested;
    private boolean resumed;
    private int attempts;
    private final Runnable attempt = this::requestDismiss;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable deadline = this::finish;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        AndroidDiagnostics.event(this, "UPDATE_KEYGUARD", "stage=HELPER_CREATE");
        if (!permitted()) {
            AndroidDiagnostics.event(this, "UPDATE_KEYGUARD", "stage=HELPER_NOT_ALLOWED");
            finish(); return;
        }
        if (android.os.Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true);
            setTurnScreenOn(true);
        } else {
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED |
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON);
        }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        TextView label = new TextView(this);
        label.setText("正在准备 APK 更新…");
        label.setGravity(android.view.Gravity.CENTER);
        setContentView(label);
        handler.postDelayed(deadline, 8500);
    }

    private boolean permitted() {
        try {
            KeyguardManager keyguard = getSystemService(KeyguardManager.class);
            android.telephony.TelephonyManager phone =
                    getSystemService(android.telephony.TelephonyManager.class);
            return keyguard != null && !keyguard.isDeviceSecure() && !keyguard.isKeyguardSecure()
                    && ShizukuApkInstaller.preparationAllowed()
                    && ShizukuTelephonyBridge.isReady()
                    && phone != null && phone.getCallState() == android.telephony.TelephonyManager.CALL_STATE_IDLE
                    && "IDLE".equals(CallMonitorService.lastState);
        } catch (Throwable unavailable) { return false; }
    }

    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        AndroidDiagnostics.event(this, "UPDATE_KEYGUARD", "stage=HELPER_RESUME");
        handler.postDelayed(attempt, 350);
    }

    @Override protected void onPause() {
        resumed = false;
        handler.removeCallbacks(attempt);
        super.onPause();
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused && resumed) {
            handler.removeCallbacks(attempt);
            handler.postDelayed(attempt, 150);
        }
    }

    private void requestDismiss() {
        // Some OEM lock screens never dispatch window focus. A resumed,
        // show-when-locked Activity may still request platform dismissal.
        if (!resumed || requested || isFinishing()) return;
        if (!permitted()) { finish(); return; }
        KeyguardManager keyguard = getSystemService(KeyguardManager.class);
        if (!keyguard.isKeyguardLocked()) { finish(); return; }
        if (++attempts > 3) { finish(); return; }
        requested = true;
        AndroidDiagnostics.event(this, "UPDATE_KEYGUARD", "stage=DISMISS_REQUEST");
        try {
            keyguard.requestDismissKeyguard(this, new KeyguardManager.KeyguardDismissCallback() {
                @Override public void onDismissSucceeded() {
                    AndroidDiagnostics.event(UpdatePreparationActivity.this, "UPDATE_KEYGUARD", "stage=DISMISS_SUCCEEDED");
                    finish();
                }
                @Override public void onDismissCancelled() {
                    AndroidDiagnostics.event(UpdatePreparationActivity.this, "UPDATE_KEYGUARD", "stage=DISMISS_CANCELLED");
                    finish();
                }
                @Override public void onDismissError() {
                    AndroidDiagnostics.event(UpdatePreparationActivity.this, "UPDATE_KEYGUARD", "stage=DISMISS_ERROR");
                    requested = false;
                    if (resumed && attempts < 3) handler.postDelayed(attempt, 500);
                    else finish();
                }
            });
        } catch (RuntimeException unavailable) {
            AndroidDiagnostics.event(this, "UPDATE_KEYGUARD", "stage=DISMISS_EXCEPTION");
            finish();
        }
    }

    @Override protected void onDestroy() {
        handler.removeCallbacks(deadline);
        handler.removeCallbacks(attempt);
        super.onDestroy();
    }
}
