package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class SnapshotWritePolicyTest {
    @Test public void onlyConsistentIdleUsesThreeSecondInterval() {
        assertFalse(SnapshotWritePolicy.periodicWriteDue("IDLE", "IDLE", 1000, 3999));
        assertTrue(SnapshotWritePolicy.periodicWriteDue("IDLE", "IDLE", 1000, 4000));
        for (String state : new String[]{"RINGING", "OFFHOOK", "UNKNOWN"}) {
            assertTrue(SnapshotWritePolicy.periodicWriteDue("IDLE", state, 1000, 2000));
            assertTrue(SnapshotWritePolicy.periodicWriteDue(state, "IDLE", 1000, 2000));
            assertFalse(SnapshotWritePolicy.periodicWriteDue(state, state, 1000, 1999));
            assertTrue(SnapshotWritePolicy.periodicWriteDue(state, state, 1000, 2000));
        }
    }
    @Test public void failureAndClockResetNeverSuppressWrite() {
        assertTrue(SnapshotWritePolicy.periodicWriteDue("IDLE", "IDLE", -1, 100));
        assertTrue(SnapshotWritePolicy.periodicWriteDue("IDLE", "IDLE", 1000, 999));
    }
}
