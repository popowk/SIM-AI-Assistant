package com.popowk.simai.companion;

/** Bound non-destructive retries before replacing a missing Binder. */
final class AudioBindingRecoveryPolicy {
    enum Action { WAIT, PEEK, RETRY, REBUILD }
    private boolean peeked;
    private boolean retried;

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
