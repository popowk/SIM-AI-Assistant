package com.popowk.simai.companion;

/** Retry an unacknowledged registration and periodically renew a healthy
 * advertisement in case the platform silently drops it after a network change. */
final class NsdRegistrationPolicy {
    private NsdRegistrationPolicy() {}
    static boolean keep(boolean registered, long started, long now) {
        if (started < 0 || now < started) return false;
        return now - started < (registered ? 120_000L : 10_000L);
    }
}
