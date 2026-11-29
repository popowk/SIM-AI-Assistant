package com.popowk.simai.companion;

/** Exact matching of an observed call event, after transport authentication. */
final class CallIdentityGuard {
    private CallIdentityGuard() {}
    static boolean matches(boolean running, String session, int sequence, String state,
                           String expectedSession, int expectedSequence) {
        return running && session != null && !session.isEmpty() &&
                session.equals(expectedSession) && sequence > 0 &&
                sequence == expectedSequence && "OFFHOOK".equals(state);
    }
}
