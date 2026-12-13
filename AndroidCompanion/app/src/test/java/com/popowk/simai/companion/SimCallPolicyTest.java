package com.popowk.simai.companion;
import org.junit.Test;
import static org.junit.Assert.*;
public final class SimCallPolicyTest {
    @Test public void idleSecondCardDoesNotHideRinging() {
        SimCallPolicy.Observation x = SimCallPolicy.observe(new int[]{4,8}, new String[]{"IDLE","RINGING"});
        assertEquals("RINGING", x.state);
        assertEquals(8, x.uniqueSubscription);
        assertTrue(x.allowsControl("RINGING",8));
        assertFalse(x.allowsControl("RINGING",4));
        assertFalse(x.allowsControl("RINGING",-1));
    }
    @Test public void overlappingAndUnknownCallsCannotBeControlled() {
        SimCallPolicy.Observation x = SimCallPolicy.observe(new int[]{4,8}, new String[]{"OFFHOOK","RINGING"});
        assertEquals("OFFHOOK", x.state);
        assertFalse(x.allowsControl("OFFHOOK",4));
        assertFalse(x.allowsControl("RINGING",8));
        assertFalse(SimCallPolicy.observe(new int[]{4,8}, new String[]{"RINGING","UNKNOWN"}).allowsControl("RINGING",4));
        assertFalse(SimCallPolicy.observe(new int[]{4,4}, new String[]{"IDLE","RINGING"}).allowsControl("RINGING",4));
    }
    @Test public void callerNumberRequiresMatchingRingingSubscription() {
        SimCallPolicy.Observation x = SimCallPolicy.observe(new int[]{4,8}, new String[]{"IDLE","RINGING"});
        assertTrue(x.allowsCallerNumber(8,8));
        assertFalse(x.allowsCallerNumber(4,8));
        assertFalse(x.allowsCallerNumber(-1,8));
        assertFalse(x.allowsCallerNumber(8,4));
        assertFalse(SimCallPolicy.observe(new int[]{4,8},new String[]{"RINGING","RINGING"}).allowsCallerNumber(8,8));
        assertTrue(SimCallPolicy.observe(new int[]{4},new String[]{"RINGING"}).allowsCallerNumber(-1,-1));
        assertFalse(SimCallPolicy.observe(new int[]{4},new String[]{"RINGING"}).allowsCallerNumber(8,-1));
    }

    @Test public void knownCallCannotFallBackToDifferentOrMissingSubscription() {
        assertFalse(SimCallPolicy.observe(new int[]{8},new String[]{"RINGING"}).allowsControl("RINGING",4));
        assertFalse(SimCallPolicy.observe(new int[0],new String[0]).allowsControl("RINGING",4));
        assertFalse(SimCallPolicy.observe(new int[0],new String[0]).allowsControl("RINGING",-1));
        assertTrue(SimCallPolicy.observe(new int[]{4},new String[]{"RINGING"}).allowsControl("RINGING",4));
        assertTrue(SimCallPolicy.observe(new int[]{4},new String[]{"RINGING"}).allowsControl("RINGING",-1));
    }
}
