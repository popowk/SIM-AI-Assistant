package com.popowk.simai.companion;

/** Elapsed time only. No Mac traffic by itself is never grounds for a restart. */
final class WirelessWatchdog {
    enum Action { NONE, REFRESH, RETRY, HEALTHY, REBIND }
    private long generation;
    private long due = -1;
    private long lastRefresh = -1;
    private int strikes;

    synchronized void replied(long now) {
        generation++;
        strikes = 0;
        due = now + 20_000;
        lastRefresh = -1;
    }

    synchronized void reset() {
        generation++;
        strikes = 0;
        due = lastRefresh = -1;
    }

    synchronized long begin(long now, boolean idle) {
        if (due < 0) return -1;
        if (!idle) {
            strikes = 0;
            due = now + 20_000;
            return -1;
        }
        if (now < due) return -1;
        due = now + 120_000;
        return generation;
    }

    synchronized Action finish(long ticket, long now, boolean ok, boolean idle) {
        if (ticket < 0 || generation != ticket || !idle) return Action.NONE;
        if (!ok) {
            if (++strikes < 2) {
                due = now + 5_000;
                return Action.RETRY;
            }
            strikes = 0;
            due = now + 120_000;
            return Action.REBIND;
        }
        strikes = 0;
        // A Mac can sleep or deliberately stop polling. The regular advertiser
        // already renews every two minutes. Do not churn it on every probe.
        due = now + 120_000;
        if (lastRefresh >= 0) return Action.HEALTHY;
        lastRefresh = now;
        return Action.REFRESH;
    }
}
