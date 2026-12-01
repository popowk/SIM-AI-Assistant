package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class CallTerminationPolicyTest {
    private boolean matches(String state, String session, int seq, boolean rejecting) {
        return CallTerminationPolicy.matches(true, session, seq, state,
                "session-a", 12, rejecting, true);
    }

    @Test public void requiresCorrectStateForEachAction() {
        assertTrue(matches("OFFHOOK", "session-a", 12, false));
        assertTrue(matches("RINGING", "session-a", 12, true));
        assertFalse(matches("RINGING", "session-a", 12, false));
        assertFalse(matches("OFFHOOK", "session-a", 12, true));
        assertFalse(matches("IDLE", "session-a", 12, false));
    }

    @Test public void rejectsLaterCallsAndMonitorReplacement() {
        assertFalse(matches("OFFHOOK", "session-a", 15, false));
        assertFalse(matches("RINGING", "session-a", 15, true));
        assertFalse(matches("OFFHOOK", "session-b", 12, false));
    }

    @Test public void requiresActiveMonitorAndActualState() {
        assertFalse(CallTerminationPolicy.matches(false, "a", 12, "OFFHOOK", "a", 12, false, true));
        assertFalse(CallTerminationPolicy.matches(true, "a", 12, "OFFHOOK", "a", 12, false, false));
        assertFalse(CallTerminationPolicy.matches(true, "", 0, "OFFHOOK", "", 0, false, true));
    }
}
