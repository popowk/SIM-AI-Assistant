package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public class EarlyAudioFallbackTest {
    @Test public void startsBeforeShortProcessLifetime() {
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(1999, true, false, false, false, 1999, 0));
        assertTrue(AudioBindingRecoveryPolicy.shouldProbeFallback(2000, true, false, false, false, 2000, 0));
        assertTrue(AudioBindingRecoveryPolicy.shouldProbeFallback(12000, true, false, false, false, 12000, 0));
    }
    @Test public void respectsCallBinderAndRateLimit() {
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(3000, false, false, false, false, 3000, 0));
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(3000, true, true, false, false, 3000, 0));
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(3000, true, false, true, false, 3000, 0));
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(3000, true, false, false, true, 3000, 0));
        assertFalse(AudioBindingRecoveryPolicy.shouldProbeFallback(16000, true, false, false, false, 16000, 17000));
        assertTrue(AudioBindingRecoveryPolicy.shouldProbeFallback(17000, true, false, false, false, 17000, 17000));
    }
    @Test public void doesNotTreatCapabilityFailureAsReady() {
        assertEquals(ShizukuShellAudio.ProbeResult.READY, ShizukuShellAudio.classifyExit(0));
        for (int code : new int[]{1,2,3,4,5,6,7,8,9,127,255})
            assertNotEquals(ShizukuShellAudio.ProbeResult.READY, ShizukuShellAudio.classifyExit(code));
    }
}
