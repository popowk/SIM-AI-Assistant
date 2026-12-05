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
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable deadline = this::finish;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (!permitted()) { finish(); return; }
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
        handler.postDelayed(deadline, 6500);
    }

    private boolean permitted() {
        try {
            KeyguardManager keyguard = getSystemService(KeyguardManager.class);
            android.telephony.TelephonyManager phone =
                    getSystemService(android.telephony.TelephonyManager.class);
            return keyguard != null && !keyguard.isDeviceSecure() && !keyguard.isKeyguardSecure()
                    && ShizukuTelephonyBridge.isReady()
                    && phone != null && phone.getCallState() == android.telephony.TelephonyManager.CALL_STATE_IDLE
                    && "IDLE".equals(CallMonitorService.lastState);
        } catch (Throwable unavailable) { return false; }
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (!focused || requested || isFinishing()) return;
        if (!permitted()) { finish(); return; }
        requested = true;
        KeyguardManager keyguard = getSystemService(KeyguardManager.class);
        if (!keyguard.isKeyguardLocked()) { finish(); return; }
        keyguard.requestDismissKeyguard(this, new KeyguardManager.KeyguardDismissCallback() {
            @Override public void onDismissSucceeded() { finish(); }
            @Override public void onDismissCancelled() { finish(); }
            @Override public void onDismissError() { finish(); }
        });
    }

    @Override protected void onDestroy() {
        handler.removeCallbacks(deadline);
        super.onDestroy();
    }
}
