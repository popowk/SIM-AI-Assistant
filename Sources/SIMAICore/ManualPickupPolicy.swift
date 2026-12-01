import Foundation

/// Allows GPT audio for a manually answered call that SIM AI actually saw
/// ringing. This NEVER gives the app permission to hang up that call.
public enum ManualPickupPolicy {
    public static func isSameTrackedCall(
        state: String,
        session: String,
        sequence: Int,
        ringSession: String,
        ringSequence: Int,
        automationEnabled: Bool,
        voiceStartedForRing: Bool,
        automaticAnswerAcknowledged: Bool
    ) -> Bool {
        automationEnabled && voiceStartedForRing &&
        !automaticAnswerAcknowledged &&
        state == "OFFHOOK" &&
        !ringSession.isEmpty && session == ringSession &&
        ringSequence > 0 && ringSequence < Int.max && sequence == ringSequence + 1
    }
}

/// An answer result may affect only the exact ring that issued the request
/// or its immediately following OFFHOOK transition. Never a later call.
public enum CallAnswerReplyPolicy {
    public static func matches(state: String, session: String, sequence: Int,
                               ringSession: String, ringSequence: Int) -> Bool {
        guard !ringSession.isEmpty, session == ringSession,
              ringSequence > 0, ringSequence < Int.max else { return false }
        return (state == "RINGING" && sequence == ringSequence) ||
            (state == "OFFHOOK" && sequence == ringSequence + 1)
    }
}
