package com.popowk.simai.companion;

/** Periodic private snapshot writes only; never throttle call events or requests. */
final class SnapshotWritePolicy {
    private SnapshotWritePolicy() {}

    static boolean periodicWriteDue(String callbackState, String realState, long lastSuccess, long now) {
        if (lastSuccess < 0 || now < lastSuccess) return true;
        long interval = "IDLE".equals(callbackState) && "IDLE".equals(realState) ? 3000L : 1000L;
        return now - lastSuccess >= interval;
    }
}
