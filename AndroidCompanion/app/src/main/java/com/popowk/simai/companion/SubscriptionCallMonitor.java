package com.popowk.simai.companion;

import android.content.Context;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyCallback;
import android.telephony.TelephonyManager;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.concurrent.Executor;

/** Android 12+ only. Each active subscription has its own callback.
 * Queries remain the fallback if registration is unavailable on an OEM. */
final class SubscriptionCallMonitor {
    private final Context context;
    private final TelephonyManager phone;
    private final Executor executor;
    private final Runnable changed;
    private final HashMap<Integer, Registration> registrations = new HashMap<>();
    private final SubscriptionManager manager;
    private volatile boolean stopped;
    private final SubscriptionManager.OnSubscriptionsChangedListener listener =
            new SubscriptionManager.OnSubscriptionsChangedListener() {
                @Override public void onSubscriptionsChanged() { refresh(); }
            };
    SubscriptionCallMonitor(Context context, TelephonyManager phone, Executor executor, Runnable changed) {
        this.context = context;
        this.phone = phone;
        this.executor = executor;
        this.changed = changed;
        this.manager = context.getSystemService(SubscriptionManager.class);
    }
    void start() {
        if (manager == null) return;
        try { manager.addOnSubscriptionsChangedListener(executor, listener); }
        catch (RuntimeException ignored) {}
        executor.execute(this::refresh);
    }
    private void refresh() {
        synchronized (this) {
            if (stopped) return;
            List<SubscriptionInfo> active;
            try { active = SimCardInventory.active(context); }
            catch (RuntimeException unavailable) { return; }
            if (active == null) return;
            HashSet<Integer> wanted = new HashSet<>();
            for (SubscriptionInfo card : active) wanted.add(card.getSubscriptionId());
            java.util.Iterator<java.util.Map.Entry<Integer, Registration>> it = registrations.entrySet().iterator();
            while (it.hasNext()) {
                java.util.Map.Entry<Integer, Registration> entry = it.next();
                if (!wanted.contains(entry.getKey())) { entry.getValue().close(); it.remove(); }
            }
            for (int id : wanted) {
                if (registrations.containsKey(id)) continue;
                try {
                    Registration registration = new Registration(phone.createForSubscriptionId(id));
                    registrations.put(id, registration);
                    try { registration.phone.registerTelephonyCallback(executor, registration); }
                    catch (RuntimeException denied) { registrations.remove(id); registration.close(); }
                } catch (RuntimeException ignored) {}
            }
        }
        if (!stopped) changed.run();
    }
    synchronized void stop() {
        stopped = true;
        if (manager != null) try { manager.removeOnSubscriptionsChangedListener(listener); }
        catch (RuntimeException ignored) {}
        for (Registration registration : registrations.values()) registration.close();
        registrations.clear();
    }
    private final class Registration extends TelephonyCallback implements TelephonyCallback.CallStateListener {
        final TelephonyManager phone;
        Registration(TelephonyManager phone) { this.phone = phone; }
        @Override public void onCallStateChanged(int ignored) {
            synchronized (SubscriptionCallMonitor.this) {
                if (stopped || !registrations.containsValue(this)) return;
            }
            changed.run();
        }
        void close() {
            try { phone.unregisterTelephonyCallback(this); } catch (RuntimeException ignored) {}
        }
    }
}
