package com.popowk.simai.companion;

/** Only suppress unchanged healthy diagnostic rows, never transport work. */
final class WirelessStatusLogPolicy {
    private String lastDetail;
    private long lastLoggedAt = -1;

    boolean shouldLog(String detail, boolean healthy, long now) {
        if (lastLoggedAt < 0 || now < lastLoggedAt || !detail.equals(lastDetail) ||
                now - lastLoggedAt >= (healthy ? 60_000L : 15_000L)) {
            lastDetail = detail;
            lastLoggedAt = now;
            return true;
        }
        return false;
    }
}
