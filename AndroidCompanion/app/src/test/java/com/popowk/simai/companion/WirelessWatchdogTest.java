package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;
import static com.popowk.simai.companion.WirelessWatchdog.Action.*;

public final class WirelessWatchdogTest {
    @Test public void idleMacNeverRestartsHealthyListener() {
        WirelessWatchdog w = new WirelessWatchdog();
        assertEquals(-1, w.begin(999999, true));
        w.replied(0);
        assertEquals(-1, w.begin(19999, true));
        assertEquals(REFRESH, w.finish(w.begin(20000, true), 20001, true, true, false));
        int probes = 0;
        for (long now = 21000; now < 77400000; now += 1000) {
            long id = w.begin(now, true);
            if (id < 0) continue;
            probes++;
            assertEquals(HEALTHY, w.finish(id, now, true, true, false));
        }
        assertTrue(probes > 0 && probes <= 645);
    }

    @Test public void repeatedFailedLocalProbesPermitBoundedRebind() {
        WirelessWatchdog w = new WirelessWatchdog();
        w.replied(0);
        assertEquals(RETRY, w.finish(w.begin(20000, true), 20001, false, true, false));
        assertEquals(-1, w.begin(25000, true));
        assertEquals(REBIND, w.finish(w.begin(25001, true), 25002, false, true, false));
        assertEquals(-1, w.begin(145001, true));
        assertEquals(RETRY, w.finish(w.begin(145002, true), 145003, false, true, false));
    }

    @Test public void recoveryCallOrStopCancelsOldProbe() {
        WirelessWatchdog w = new WirelessWatchdog();
        w.replied(0);
        long first = w.begin(20000, true);
        w.replied(20001);
        assertEquals(NONE, w.finish(first, 20002, false, true, false));
        assertEquals(-1, w.begin(40001, false));
        assertEquals(-1, w.begin(60000, true));
        assertEquals(NONE, w.finish(w.begin(60001, true), 60002, false, false, false));
        long last = w.begin(190000, true);
        w.reset();
        assertEquals(NONE, w.finish(last, 190001, false, true, false));
        assertEquals(-1, w.begin(300000, true));
    }

    @Test public void interruptedSecondCheckCannotCountAgainstNextIdlePeriod() {
        WirelessWatchdog w = new WirelessWatchdog();
        w.replied(0);
        assertEquals(RETRY, w.finish(w.begin(20000, true), 20001, false, true, false));
        long ticket = w.begin(25001, true);
        assertEquals(NONE, w.finish(ticket, 25002, false, false, false));
        assertEquals(NONE, w.finish(ticket, 25003, false, true, false));
        assertEquals(-1, w.begin(45001, true));
        assertEquals(RETRY, w.finish(w.begin(45002, true), 45003, false, true, false));
    }

    @Test public void busyClientDefersRebindWithoutTwoMinuteBlindSpot() {
        WirelessWatchdog w = new WirelessWatchdog();
        w.replied(0);
        long ticket = w.begin(20000, true);
        assertEquals(RETRY, w.finish(ticket, 20001, false, true, false));
        assertEquals(NONE, w.finish(ticket, 20002, false, true, false));
        assertEquals(NONE, w.finish(w.begin(25001, true), 25002, false, true, true));
        assertEquals(-1, w.begin(30001, true));
        assertEquals(RETRY, w.finish(w.begin(30002, true), 30003, false, true, false));
        assertEquals(REBIND, w.finish(w.begin(35003, true), 35004, false, true, false));
    }
}
