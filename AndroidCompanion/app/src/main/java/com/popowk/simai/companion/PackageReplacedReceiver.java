package com.popowk.simai.companion;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;

/** Restore only the user's previously enabled monitor after a package upgrade.
 * The new process receives this protected system broadcast even if the old
 * installer process was killed during package replacement. */
public final class PackageReplacedReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (intent == null || !Intent.ACTION_MY_PACKAGE_REPLACED.equals(intent.getAction())) return;
        AndroidDiagnostics.init(context);
        if (!context.getSharedPreferences("simai_initial_setup", Context.MODE_PRIVATE)
                .getBoolean("phone_state_monitor_desired", true)) {
            AndroidDiagnostics.event(context, "APK_REPLACED", "monitor=USER_DISABLED");
            return;
        }
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                != PackageManager.PERMISSION_GRANTED) {
            AndroidDiagnostics.event(context, "APK_REPLACED", "monitor=PERMISSION_MISSING");
            return;
        }
        if (!CallMonitorService.running) {
            try {
                context.startForegroundService(new Intent(context, CallMonitorService.class));
                AndroidDiagnostics.event(context, "APK_REPLACED", "monitor=RESTART_REQUESTED");
            } catch (Exception denied) {
                AndroidDiagnostics.event(context, "APK_REPLACED",
                        "monitor=RESTART_DENIED error=" + denied.getClass().getSimpleName());
            }
        }
        // USB ADB already launches the Activity from the installing host.
        // For the opted-in Wi-Fi monitor, recover even if an older installer
        // was killed during replacement. Keep this bounded below the receiver
        // deadline; no new permission prompts or lock-screen dismissal.
        if (!SecurePhoneBridge.isEnabled(context)) return;
        final Context app = context.getApplicationContext();
        final PendingResult pending = goAsync();
        new Thread(() -> {
            try {
                long deadline = android.os.SystemClock.elapsedRealtime() + 2500;
                while (!ShizukuTelephonyBridge.isReady() &&
                        android.os.SystemClock.elapsedRealtime() < deadline) {
                    Thread.sleep(150);
                }
                if (!app.getSharedPreferences("simai_initial_setup", Context.MODE_PRIVATE)
                        .getBoolean("phone_state_monitor_desired", true) ||
                        !SecurePhoneBridge.isEnabled(app)) return;
                ShizukuTelephonyBridge.grantCallerIdOnce(app);
                ShizukuTelephonyBridge.grantSendSmsOnce(app);
                boolean requested = ShizukuTelephonyBridge.launchCompanionAfterUpdate(app);
                AndroidDiagnostics.event(app, "APK_REPLACED",
                        requested ? "activity=START_REQUESTED" : "activity=NOT_AVAILABLE");
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            } finally {
                pending.finish();
            }
        }, "SIMAI-UpdateLaunch").start();
    }
}
