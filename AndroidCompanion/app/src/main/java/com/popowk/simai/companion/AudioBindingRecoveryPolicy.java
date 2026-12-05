package com.popowk.simai.companion;

/** Bound non-destructive retries before replacing a missing Binder. */
final class AudioBindingRecoveryPolicy {
    enum Action { WAIT, PEEK, RETRY, REBUILD }
    private boolean peeked;
    private boolean retried;

    static boolean shouldProbeFallback(long elapsedMs, boolean idle, boolean binderPresent,
                                       boolean probing, boolean verified, long now, long nextProbe) {
        // This check is independent of the slower Binder peek/rebuild schedule.
        return elapsedMs >= 2000 && idle && !binderPresent && !probing &&
                !verified && now >= nextProbe;
    }

    Action next(long elapsedMs) {
        if (elapsedMs >= 90000) return Action.REBUILD;
        if (elapsedMs >= 35000 && !retried) {
            retried = true;
            return Action.RETRY;
        }
        if (elapsedMs >= 15000 && !peeked) {
            peeked = true;
            return Action.PEEK;
        }
        return Action.WAIT;
    }

    void reset() {
        peeked = false;
        retried = false;
    }
}
