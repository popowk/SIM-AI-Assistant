package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.assertEquals;

public class AudioBindingRecoveryPolicyTest {
    @Test public void avoidDestroyingSlowStartupAtThirtySeconds() {
        AudioBindingRecoveryPolicy p = new AudioBindingRecoveryPolicy();
        assertEquals(AudioBindingRecoveryPolicy.Action.WAIT, p.next(14999));
        assertEquals(AudioBindingRecoveryPolicy.Action.PEEK, p.next(15000));
        assertEquals(AudioBindingRecoveryPolicy.Action.WAIT, p.next(30000));
        assertEquals(AudioBindingRecoveryPolicy.Action.RETRY, p.next(35000));
        assertEquals(AudioBindingRecoveryPolicy.Action.WAIT, p.next(89999));
        assertEquals(AudioBindingRecoveryPolicy.Action.REBUILD, p.next(90000));
        p.reset();
        assertEquals(AudioBindingRecoveryPolicy.Action.PEEK, p.next(15000));
    }
}
