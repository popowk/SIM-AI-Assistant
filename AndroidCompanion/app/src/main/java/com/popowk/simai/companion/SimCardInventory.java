package com.popowk.simai.companion;

import android.content.Context;
import android.os.Build;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.List;

/** Active subscription identifiers and slot numbers only. Never read IMSI,
 * ICCID, phone numbers or contacts. Per-card state is an observational hint. */
final class SimCardInventory {
    private SimCardInventory() {}

    static List<SubscriptionInfo> active(Context context) {
        SubscriptionManager manager = context.getSystemService(SubscriptionManager.class);
        return manager == null ? null : manager.getActiveSubscriptionInfoList();
    }

    static boolean matches(Context context, int subscription, int slot) {
        try {
            List<SubscriptionInfo> cards = active(context);
            if (cards != null) for (SubscriptionInfo card : cards) {
                if (card.getSubscriptionId() == subscription && card.getSimSlotIndex() == slot) return true;
            }
        } catch (RuntimeException unavailable) {}
        return false;
    }

    static SimCallPolicy.Observation observe(JSONArray cards) {
        if (cards == null) return SimCallPolicy.observe(new int[0], new String[0]);
        int[] ids = new int[cards.length()];
        String[] states = new String[cards.length()];
        for (int i = 0; i < cards.length(); i++) {
            JSONObject row = cards.optJSONObject(i);
            ids[i] = row == null ? -1 : row.optInt("subscriptionId", -1);
            states[i] = row == null ? "" : row.optString("state", "");
        }
        return SimCallPolicy.observe(ids, states);
    }

    static boolean controlAllowed(Context context, String required, int trackedSubscription) {
        if (Build.VERSION.SDK_INT < 31) return true;
        return observe(read(context)).allowsControl(required, trackedSubscription);
    }

    static JSONArray read(Context context) {
        try {
            List<SubscriptionInfo> cards = active(context);
            if (cards == null || cards.size() > 8) return new JSONArray();
            JSONArray result = new JSONArray();
            TelephonyManager phone = context.getSystemService(TelephonyManager.class);
            for (SubscriptionInfo card : cards) {
                int subscription = card.getSubscriptionId(), slot = card.getSimSlotIndex();
                if (!SubscriptionManager.isValidSubscriptionId(subscription) || slot < 0 || slot >= 8) continue;
                JSONObject row = new JSONObject();
                row.put("subscriptionId", subscription);
                row.put("slot", slot);
                if (Build.VERSION.SDK_INT >= 31 && phone != null) {
                    try {
                        int state = phone.createForSubscriptionId(subscription).getCallStateForSubscription();
                        row.put("state", state == TelephonyManager.CALL_STATE_RINGING ? "RINGING" :
                                state == TelephonyManager.CALL_STATE_OFFHOOK ? "OFFHOOK" :
                                state == TelephonyManager.CALL_STATE_IDLE ? "IDLE" : "UNKNOWN");
                    } catch (RuntimeException unavailable) {}
                }
                result.put(row);
            }
            return result;
        } catch (Exception unavailable) { return new JSONArray(); }
    }
}
