package com.popowk.simai.companion;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.telephony.SmsManager;
import android.telephony.SubscriptionManager;
import android.os.SystemClock;
import org.json.JSONObject;
import java.util.ArrayList;

/** Only a single explicit desktop request; never log content or retry a send. */
final class OutgoingSms {
    private static long nextAllowed;
    private OutgoingSms() {}

    static synchronized String submit(Context context, JSONObject request,
                                      java.util.function.BooleanSupplier allowed) {
        String id = request.optString("id", "");
        String number = request.optString("number", "");
        String message = request.optString("message", "");
        if (!id.matches("[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}") ||
                !number.matches("[+]?[0-9]{3,20}") || message.trim().isEmpty() ||
                message.length() > 500) return "INVALID_SMS";
        if (context.checkSelfPermission(Manifest.permission.SEND_SMS)
                != PackageManager.PERMISSION_GRANTED) return "SEND_PERMISSION_REQUIRED";
        if (!allowed.getAsBoolean()) return "PHONE_BUSY";
        SharedPreferences prefs = context.getSharedPreferences("simai_outgoing_sms", Context.MODE_PRIVATE);
        String recent = prefs.getString("recent_ids", "");
        if (recent == null) recent = "";
        if (java.util.Arrays.asList(recent.split(",")).contains(id)) return "DUPLICATE_REQUEST";
        if (SystemClock.elapsedRealtime() < nextAllowed) return "PHONE_BUSY";
        try {
            boolean explicit = request.has("subscriptionId") || request.has("simSlot");
            int subscription = explicit ? request.optInt("subscriptionId", -1) : SubscriptionManager.getDefaultSmsSubscriptionId();
            int slot = request.optInt("simSlot", -1);
            if (explicit && (!SubscriptionManager.isValidSubscriptionId(subscription) || slot < 0 ||
                    !SimCardInventory.matches(context, subscription, slot))) return "SIM_SELECTION_CHANGED";
            if (!SubscriptionManager.isValidSubscriptionId(subscription)) return "NO_DEFAULT_SIM";
            SmsManager sms = SmsManager.getSmsManagerForSubscriptionId(subscription);
            ArrayList<String> parts = sms.divideMessage(message);
            if (parts == null || parts.isEmpty() || parts.size() > 10) return "INVALID_SMS";
            if (!allowed.getAsBoolean()) return "PHONE_BUSY";
            if (explicit && !SimCardInventory.matches(context, subscription, slot)) return "SIM_SELECTION_CHANGED";
            // Reserve the request before the irreversible modem submission.
            String[] ids = recent.isEmpty() ? new String[0] : recent.split(",");
            StringBuilder next = new StringBuilder();
            for (int i = Math.max(0, ids.length - 31); i < ids.length; i++)
                next.append(ids[i]).append(',');
            next.append(id);
            if (!prefs.edit().putString("recent_ids", next.toString()).commit()) return "SMS_UNAVAILABLE";
            nextAllowed = SystemClock.elapsedRealtime() + 3000;
            if (parts.size() == 1) sms.sendTextMessage(number, null, message, null, null);
            else sms.sendMultipartTextMessage(number, null, parts, null, null);
            return "SUBMITTED";
        } catch (SecurityException denied) {
            return "SEND_PERMISSION_REQUIRED";
        } catch (Throwable uncertain) {
            return "SMS_UNCERTAIN";
        }
    }
}
