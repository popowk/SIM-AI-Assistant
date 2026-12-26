package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class IdleDiagnosticPolicyTest {
    private static final String IDLE = "active=true state=IDLE actual=IDLE";
    private static final String READY = "enabled=true shizuku=true listening=true audio=true trust=true stage=LISTENING";
    private static final String SERVICE = "running=true interactive=false locked=true idle=false powerSave=false ignoreBatteryOpt=true backgroundRestricted=false cpuLock=true wifiLock=true";

    @Test public void eightHourStandbyHasBoundedWrites() {
        IdleDiagnosticPolicy p = new IdleDiagnosticPolicy();
        int kept = 0;
        for (long now = 0; now < 8 * 3_600_000L; now += 30_000) {
            if (p.keep("SERVICE_HEARTBEAT", SERVICE, now)) kept++;
            if (p.keep("SNAPSHOT_HEARTBEAT", IDLE, now)) kept++;
            if (now % 60_000 == 0 && p.keep("WIFI_TLS_STATUS", READY, now)) kept++;
        }
        assertEquals(288, kept);
    }

    @Test public void transitionsFaultsAndMissingSamplesAreVisible() {
        IdleDiagnosticPolicy p = new IdleDiagnosticPolicy();
        assertTrue(p.keep("SERVICE_HEARTBEAT", SERVICE, 0));
        assertTrue(p.keep("SERVICE_HEARTBEAT", SERVICE.replace("locked=true", "locked=false"), 30_000));
        assertTrue(p.keep("WIFI_TLS_STATUS", READY, 0));
        for (int i = 1; i <= 2; i++) {
            assertTrue(p.keep("SERVICE_HEARTBEAT", SERVICE.replace("wifiLock=true", "wifiLock=false"), 30_000 + i));
            assertTrue(p.keep("WIFI_TLS_STATUS", READY.replace("audio=true", "audio=false"), i));
            assertTrue(p.keep("SNAPSHOT_HEARTBEAT", IDLE.replace("IDLE", "RINGING"), i));
            assertTrue(p.keep("WIFI_TLS_CLIENT_FAILURE", "stage=HANDSHAKE", i));
        }
        assertTrue(p.keep("WIFI_TLS_STATUS", READY, 3));
        assertFalse(p.keep("WIFI_TLS_STATUS", READY, 60_003));
        assertTrue(p.keep("WIFI_TLS_STATUS", READY, 170_000));
        assertTrue(p.keep("WIFI_TLS_STATUS", READY, 0));
    }

    @Test public void firstReplyAndNormalPollsDoNotReportGaps() {
        IdleDiagnosticPolicy p = new IdleDiagnosticPolicy();
        assertEquals(0, p.replyGap(123456));
        assertEquals(0, p.replyGap(123457));
        assertEquals(15000, p.replyGap(138457));
        assertEquals(0, p.replyGap(138458));
        assertEquals(0, p.replyGap(1));
    }
}
