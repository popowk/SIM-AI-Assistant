package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class WirelessStatusLogPolicyTest {
    @Test public void stableHealthyRowsAreReduced() {
        WirelessStatusLogPolicy policy = new WirelessStatusLogPolicy();
        assertTrue(policy.shouldLog("READY", true, 0));
        assertFalse(policy.shouldLog("READY", true, 15_000));
        assertFalse(policy.shouldLog("READY", true, 59_999));
        assertTrue(policy.shouldLog("READY", true, 60_000));
    }
    @Test public void failuresAndRecoveryRemainVisible() {
        WirelessStatusLogPolicy policy = new WirelessStatusLogPolicy();
        assertTrue(policy.shouldLog("READY", true, 100));
        assertTrue(policy.shouldLog("FAILED", false, 200));
        assertFalse(policy.shouldLog("FAILED", false, 15_199));
        assertTrue(policy.shouldLog("FAILED", false, 15_200));
        assertTrue(policy.shouldLog("READY", true, 15_201));
        assertTrue(policy.shouldLog("READY", true, 10));
    }
}
