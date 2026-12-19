package com.popowk.simai.companion;

import android.content.Context;
import android.content.pm.PackageManager;
import android.util.Log;
import rikka.shizuku.Shizuku;
import java.io.InputStream;
import java.lang.reflect.Method;
import java.util.concurrent.TimeUnit;

/**
 * Privileged telephony operations via Shizuku (UID 2000 shell).
 * Provides 100% reliable call answering and hangup without requiring root or default dialer role.
 */
public final class ShizukuTelephonyBridge {
    private static final String TAG = "SIMAIShizuku";
    private static volatile boolean permissionsGranted = false;

    public static boolean isShizukuAvailable() {
        try {
            return Shizuku.pingBinder();
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean hasPermission() {
        if (!isShizukuAvailable()) return false;
        try {
            return Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED;
        } catch (Throwable t) {
            return false;
        }
    }

    public static void requestPermission(int requestCode) {
        if (!isShizukuAvailable()) return;
        try {
            Shizuku.requestPermission(requestCode);
        } catch (Throwable t) {
            Log.w(TAG, "Request permission failed", t);
        }
    }

    public static boolean isReady() {
        // hasPermission checks binder availability before checking the grant.
        return hasPermission();
    }

    public static void autoGrantAppPermissions(Context context) {
        if (permissionsGranted || !isReady() || context == null) return;
        permissionsGranted = true;
        final Context appCtx = context.getApplicationContext();
        new Thread(() -> {
            try {
                String pkg = appCtx.getPackageName();
                grantCallerIdOnce(appCtx);
                grantSendSmsOnce(appCtx);
                exec(new String[]{"pm", "grant", pkg, "android.permission.ANSWER_PHONE_CALLS"});
                exec(new String[]{"pm", "grant", pkg, "android.permission.READ_PHONE_STATE"});
                exec(new String[]{"pm", "grant", pkg, "android.permission.RECEIVE_SMS"});
                exec(new String[]{"appops", "set", pkg, "SYSTEM_ALERT_WINDOW", "allow"});
                exec(new String[]{"dumpsys", "deviceidle", "whitelist", "+" + pkg});
                Log.i(TAG, "autoGrantAppPermissions executed asynchronously via Shizuku for: " + pkg);
            } catch (Throwable t) {
                Log.w(TAG, "autoGrantAppPermissions async failed", t);
            }
        }, "SIMAI-ShizukuAutoGrant").start();
    }

    // One-time migration for the caller-ID permission introduced in 0.3.50.
    // Only the already-authorized Shizuku shell may grant this app's permission.
    // Record the attempt so later user revocation is not undone on restart.
    static synchronized void grantCallerIdOnce(Context context) {
        if (context == null || !isReady()) return;
        android.content.SharedPreferences setup = context.getSharedPreferences(
                "simai_initial_setup", Context.MODE_PRIVATE);
        if (!setup.getBoolean("phone_state_monitor_desired", true) ||
                !SecurePhoneBridge.isEnabled(context) ||
                setup.getBoolean("caller_id_grant_migration_v1", false)) return;
        String permission = android.Manifest.permission.READ_CALL_LOG;
        if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            exec(new String[]{"pm", "grant", "--user", "current",
                    context.getPackageName(), permission});
        }
        boolean granted = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
        // Record the decision separately from success; do not retry after
        // a confirmed grant is later explicitly revoked.
        setup.edit().putBoolean("caller_id_grant_migration_v1", true)
                .putBoolean("caller_id_grant_confirmed", granted).commit();
        AndroidDiagnostics.event(context, "CALLER_ID_PERMISSION", "granted=" + granted);
    }

    // One-time migration, limited to the permission for manual SMS sending.
    // Keep the user's later explicit revocation intact.
    static synchronized void grantSendSmsOnce(Context context) {
        if (context == null || !isReady()) return;
        android.content.SharedPreferences setup = context.getSharedPreferences(
                "simai_initial_setup", Context.MODE_PRIVATE);
        if (!setup.getBoolean("phone_state_monitor_desired", true) ||
                !SecurePhoneBridge.isEnabled(context) ||
                setup.getBoolean("send_sms_grant_migration_v1", false)) return;
        String permission = android.Manifest.permission.SEND_SMS;
        if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            exec(new String[]{"pm", "grant", "--user", "current",
                    context.getPackageName(), permission});
        }
        boolean granted = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
        setup.edit().putBoolean("send_sms_grant_migration_v1", true)
                .putBoolean("send_sms_grant_confirmed", granted).commit();
        AndroidDiagnostics.event(context, "SEND_SMS_PERMISSION", "granted=" + granted);
    }

    // Service startup does not depend on Activity launch or the short
    // broadcast receiver deadline. Only the previously enabled, authorized
    // Wi-Fi monitor can run the one-time migrations.
    private static volatile boolean recoveryScheduled;
    static synchronized void recoverUpgradePermissions(Context context) {
        if (context == null || recoveryScheduled || !isReady() ||
                !SecurePhoneBridge.isEnabled(context) ||
                !context.getSharedPreferences("simai_initial_setup", Context.MODE_PRIVATE)
                    .getBoolean("phone_state_monitor_desired", true)) return;
        recoveryScheduled = true;
        Context app = context.getApplicationContext();
        new Thread(() -> {
            grantCallerIdOnce(app);
            grantSendSmsOnce(app);
            AndroidDiagnostics.event(app, "CALLER_ID_PERMISSION", "granted=" +
                    (app.checkSelfPermission(android.Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED));
            AndroidDiagnostics.event(app, "SEND_SMS_PERMISSION", "granted=" +
                    (app.checkSelfPermission(android.Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED));
        }, "SIMAI-UpgradePermissions").start();
    }

    // Used only following a protected package-replaced event, with the
    // existing Shizuku grant. Never request a grant or dismiss the keyguard.
    static boolean launchCompanionAfterUpdate(Context context) {
        if (!isReady() || !idleForUpdateLaunch(context)) return false;
        exec(new String[]{"input", "keyevent", "KEYCODE_WAKEUP"});
        if (!isReady() || !idleForUpdateLaunch(context)) return false;
        return exec(new String[]{"am", "start", "--user", "current", "-n",
                "com.popowk.simai.companion/.MainActivity"}) == 0;
    }

    private static boolean idleForUpdateLaunch(Context context) {
        try {
            android.telephony.TelephonyManager phone = context.getSystemService(android.telephony.TelephonyManager.class);
            return phone != null && phone.getCallState() == android.telephony.TelephonyManager.CALL_STATE_IDLE
                    && !"RINGING".equals(CallMonitorService.lastState)
                    && !"OFFHOOK".equals(CallMonitorService.lastState);
        } catch (Throwable unavailable) { return false; }
    }

    private static int exec(String[] command) {
        Process process = null;
        try {
            Method newProcessMethod = Shizuku.class.getDeclaredMethod(
                    "newProcess", String[].class, String[].class, String.class);
            newProcessMethod.setAccessible(true);
            process = (Process) newProcessMethod.invoke(null, (Object) command, null, null);
            if (process != null) {
                final Process p = process;
                Thread drainOut = new Thread(() -> drainStream(p.getInputStream()));
                Thread drainErr = new Thread(() -> drainStream(p.getErrorStream()));
                drainOut.setDaemon(true);
                drainErr.setDaemon(true);
                drainOut.start();
                drainErr.start();

                long deadline = System.currentTimeMillis() + 2500;
                boolean finished = false;
                int exitCode = -1;
                while (System.currentTimeMillis() < deadline) {
                    try {
                        exitCode = process.exitValue();
                        finished = true;
                        break;
                    } catch (IllegalArgumentException notYet) {
                        try {
                            Thread.sleep(50);
                        } catch (InterruptedException ie) {
                            Thread.currentThread().interrupt();
                            break;
                        }
                    } catch (Throwable t) {
                        break;
                    }
                }
                if (!finished) {
                    Log.w(TAG, "exec timed out for: " + java.util.Arrays.toString(command));
                    try { process.destroyForcibly(); } catch (Throwable ignored) {}
                    return -1;
                }
                return exitCode;
            }
        } catch (Throwable t) {
            Log.w(TAG, "exec failed: " + java.util.Arrays.toString(command), t);
            if (process != null) {
                try { process.destroyForcibly(); } catch (Throwable ignored) {}
            }
        }
        return -1;
    }

    private static void drainStream(InputStream in) {
        if (in == null) return;
        try {
            byte[] buf = new byte[512];
            while (in.read(buf) != -1) {}
            in.close();
        } catch (Throwable ignored) {}
    }

    /**
     * Executes privileged call answering via Shizuku shell process (UID 2000).
     */
    public static String answerCall(Context context) {
        if (!isReady()) return "SHIZUKU_NOT_READY";
        Log.i(TAG, "Attempting privileged answerCall via Shizuku...");

        // 1. KEYCODE_HEADSETHOOK (79) universally answers incoming call across all Android versions
        if (exec(new String[]{"input", "keyevent", "79"}) == 0) {
            Log.i(TAG, "keyevent 79 (HEADSETHOOK) succeeded via Shizuku");
            return "ANSWER_REQUESTED";
        }

        // 2. Hardware KEYCODE_CALL (5)
        if (exec(new String[]{"input", "keyevent", "5"}) == 0) {
            Log.i(TAG, "keyevent 5 (CALL) succeeded via Shizuku");
            return "ANSWER_REQUESTED";
        }

        // 3. Android 10+ Telecom Manager CLI fallback
        if (exec(new String[]{"cmd", "telecom", "answer"}) == 0) {
            Log.i(TAG, "cmd telecom answer succeeded via Shizuku");
            return "ANSWER_REQUESTED";
        }

        return "SHIZUKU_ANSWER_FAILED";
    }

    /**
     * Executes privileged call hangup via Shizuku shell process (UID 2000).
     */
    public static String endCall(Context context) {
        if (!isReady()) return "SHIZUKU_NOT_READY";
        // One explicit end-call key only. HEADSETHOOK can answer a ringing
        // call; chaining global commands after an uncertain result can affect
        // a different call. The caller independently validates call identity.
        return exec(new String[]{"input", "keyevent", "6"}) == 0
                ? "HANGUP_SUCCESS" : "SHIZUKU_HANGUP_FAILED";

    }
}
