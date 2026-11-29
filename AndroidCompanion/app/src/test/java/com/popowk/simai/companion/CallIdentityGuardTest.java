package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public class CallIdentityGuardTest {
    @Test public void onlyOriginalConnectedEventMatches() {
        assertTrue(CallIdentityGuard.matches(true, "original", 12, "OFFHOOK", "original", 12));
        assertFalse(CallIdentityGuard.matches(true, "next-session", 12, "OFFHOOK", "original", 12));
        assertFalse(CallIdentityGuard.matches(true, "original", 13, "OFFHOOK", "original", 12));
        assertFalse(CallIdentityGuard.matches(true, "original", 12, "IDLE", "original", 12));
        assertFalse(CallIdentityGuard.matches(true, "original", 12, "RINGING", "original", 12));
        assertFalse(CallIdentityGuard.matches(false, "original", 12, "OFFHOOK", "original", 12));
        assertFalse(CallIdentityGuard.matches(true, "", 12, "OFFHOOK", "", 12));
        assertFalse(CallIdentityGuard.matches(true, "original", 0, "OFFHOOK", "original", 0));
    }
}
