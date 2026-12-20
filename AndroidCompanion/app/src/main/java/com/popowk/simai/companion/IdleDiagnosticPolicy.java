package com.popowk.simai.companion;

/** Owned by AndroidDiagnostics under its existing monitor. No transport timers here. */
final class IdleDiagnosticPolicy {
    private static final long IDLE_INTERVAL = 300_000;
    private final Sample service = new Sample();
    private final Sample snapshot = new Sample();
    private final Sample listener = new Sample();
    private long lastReply = -1;

    private static final class Sample {
        private String last;
        private long written, observed;

        boolean keep(String detail, long now, boolean healthy) {
            boolean keep = !healthy || !detail.equals(last) || now < observed ||
                    now - observed > 90_000 || now - written >= IDLE_INTERVAL;
            observed = now;
            last = detail;
            if (keep) written = now;
            return keep;
        }
    }

    boolean keep(String event, String detail, long now) {
        switch (event) {
            case "SERVICE_HEARTBEAT":
                return service.keep(detail, now, detail.startsWith("running=true interactive=")
                        && detail.contains(" idle=false powerSave=false ignoreBatteryOpt=true backgroundRestricted=false ")
                        && detail.endsWith("cpuLock=true wifiLock=true"));
            case "SNAPSHOT_HEARTBEAT":
                return snapshot.keep(detail, now, detail.equals("active=true state=IDLE actual=IDLE"));
            case "WIFI_TLS_STATUS":
                return listener.keep(detail, now, detail.equals(
                    "enabled=true shizuku=true listening=true audio=true trust=true stage=LISTENING"));
            default:
                return true;
        }
    }

    // A gap between replies can also be an intentional pause (e.g. PCM).
    // Record elapsed time only. Do not infer a lost connection or trigger recovery.
    long replyGap(long now) {
        long gap = lastReply < 0 ? 0 : now - lastReply;
        lastReply = now;
        return gap >= 15_000 ? gap : 0;
    }
}
