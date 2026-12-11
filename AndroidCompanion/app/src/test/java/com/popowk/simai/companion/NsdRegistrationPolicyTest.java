package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class NsdRegistrationPolicyTest {
    @Test public void pendingRegistrationHasBoundedLifetime() {
        assertTrue(NsdRegistrationPolicy.keep(false, 100, 10099));
        assertFalse(NsdRegistrationPolicy.keep(false, 100, 10100));
    }
    @Test public void registeredAdvertisementIsPeriodicallyRenewed() {
        assertTrue(NsdRegistrationPolicy.keep(true, 100, 120099));
        assertFalse(NsdRegistrationPolicy.keep(true, 100, 120100));
        assertFalse(NsdRegistrationPolicy.keep(true, 100, 99));
    }
}
