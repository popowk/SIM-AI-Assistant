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
        if (CallMonitorService.running) return;
        try {
            context.startForegroundService(new Intent(context, CallMonitorService.class));
            AndroidDiagnostics.event(context, "APK_REPLACED", "monitor=RESTART_REQUESTED");
        } catch (Exception denied) {
            AndroidDiagnostics.event(context, "APK_REPLACED",
                    "monitor=RESTART_DENIED error=" + denied.getClass().getSimpleName());
        }
    }
}
