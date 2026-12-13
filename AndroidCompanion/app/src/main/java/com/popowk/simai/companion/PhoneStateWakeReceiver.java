package com.popowk.simai.companion;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.telephony.TelephonyManager;

/** Supplement the explicitly enabled foreground listener with Android's
 * protected PHONE_STATE broadcast. Optional caller ID is never logged. */
public final class PhoneStateWakeReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (!TelephonyManager.ACTION_PHONE_STATE_CHANGED.equals(intent.getAction())) return;
        AndroidDiagnostics.init(context);
        if (!context.getSharedPreferences("simai_initial_setup", Context.MODE_PRIVATE)
                .getBoolean("phone_state_monitor_desired", true)) return;
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                != PackageManager.PERMISSION_GRANTED) return;
        String state = intent.getStringExtra(TelephonyManager.EXTRA_STATE);
        String caller = null;
        if (TelephonyManager.EXTRA_STATE_RINGING.equals(state) &&
                context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED) {
            caller = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER);
        }
        // Only use the platform subscription extra when actually supplied;
        // never infer it from default SIM or a vendor-specific slot field.
        int subscription = intent.getIntExtra(android.telephony.SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, -1);
        int value;
        if (TelephonyManager.EXTRA_STATE_RINGING.equals(state)) value = TelephonyManager.CALL_STATE_RINGING;
        else if (TelephonyManager.EXTRA_STATE_OFFHOOK.equals(state)) value = TelephonyManager.CALL_STATE_OFFHOOK;
        else if (TelephonyManager.EXTRA_STATE_IDLE.equals(state)) value = TelephonyManager.CALL_STATE_IDLE;
        else return;
        AndroidDiagnostics.event(context, "PHONE_BROADCAST", "state=" + state + " running=" + CallMonitorService.running);
        if (CallMonitorService.running) {
            CallMonitorService.deliverSystemPhoneState(value, caller, subscription);
            return;
        }
        // Only request a restart of the user's existing foreground service.
        // Android/OEM policy may deny background startup; never bypass it.
        try {
            Intent start = new Intent(context, CallMonitorService.class);
            start.putExtra("system_phone_state", value);
            if (caller != null) start.putExtra("system_caller_number", caller);
            start.putExtra("system_subscription_id", subscription);
            start.putExtra("system_phone_state_elapsed", android.os.SystemClock.elapsedRealtime());
            context.startForegroundService(start);
            CallMonitorService.note("系统电话广播请求恢复前台监听");
            AndroidDiagnostics.event(context, "BROADCAST_WAKE_REQUESTED", "");
        } catch (Exception denied) {
            CallMonitorService.note("系统电话广播恢复被系统拒绝：" + denied.getClass().getSimpleName());
            AndroidDiagnostics.event(context, "BROADCAST_WAKE_DENIED", "error=" + denied.getClass().getSimpleName());
        }
    }
}
