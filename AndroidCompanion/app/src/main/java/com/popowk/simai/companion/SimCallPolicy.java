package com.popowk.simai.companion;

import java.util.HashSet;

/** The generic Telecom answer/end APIs cannot target a subscription. */
final class SimCallPolicy {
    private SimCallPolicy() {}
    static final class Observation {
        final int count;
        final boolean complete;
        final String state;
        final int uniqueSubscription;
        Observation(int count, boolean complete, String state, int uniqueSubscription) {
            this.count = count;
            this.complete = complete;
            this.state = state;
            this.uniqueSubscription = uniqueSubscription;
        }
        boolean allowsCallerNumber(int broadcastSubscription, int tracked) {
            if (!complete || !"RINGING".equals(state) || uniqueSubscription < 0) return false;
            if (count == 1 && tracked < 0) return broadcastSubscription < 0 || broadcastSubscription == uniqueSubscription;
            return broadcastSubscription >= 0 && broadcastSubscription == tracked && uniqueSubscription == tracked;
        }
        boolean allowsControl(String required, int tracked) {
            // Preserve the existing single-SIM/legacy path only when no
            // subscription identity has been established for this call.
            if (count == 1 && tracked < 0) return true;
            return complete && tracked >= 0 && uniqueSubscription == tracked && required.equals(state);
        }
    }
    static Observation observe(int[] ids, String[] states) {
        boolean complete = ids.length > 0 && ids.length == states.length;
        HashSet<Integer> seen = new HashSet<>();
        int active = 0, unique = -1;
        boolean ringing = false, offhook = false;
        for (int i = 0; i < ids.length; i++) {
            String state = i < states.length ? states[i] : "";
            if (ids[i] < 0 || !seen.add(ids[i])) complete = false;
            if ("RINGING".equals(state) || "OFFHOOK".equals(state)) {
                active++;
                unique = ids[i];
                ringing |= "RINGING".equals(state);
                offhook |= "OFFHOOK".equals(state);
            } else if (!"IDLE".equals(state)) complete = false;
        }
        return new Observation(ids.length, complete,
                offhook ? "OFFHOOK" : ringing ? "RINGING" : complete ? "IDLE" : "UNKNOWN",
                complete && active == 1 ? unique : -1);
    }
}
