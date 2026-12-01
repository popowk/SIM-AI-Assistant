package com.popowk.simai.companion;

/** Only the exact observed ringing or connected event may be terminated. */
final class CallTerminationPolicy {
    private CallTerminationPolicy() {}

    static boolean matches(boolean active, String session, int sequence, String state,
                           String expectedSession, int expectedSequence, boolean rejecting,
                           boolean actualStateMatches) {
        return active && expectedSession != null && !expectedSession.isEmpty()
                && expectedSequence > 0 && expectedSession.equals(session)
                && sequence == expectedSequence && actualStateMatches
                && (rejecting ? "RINGING" : "OFFHOOK").equals(state);
    }
}
