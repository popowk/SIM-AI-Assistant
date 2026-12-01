/// Fail-closed gate for automatic hangup. A manual pickup is never eligible:
/// only an acknowledged automatic answer for the current OFFHOOK session can
/// request termination, and only once.
public enum AutomaticHangupPolicy {
    public static func mayRequest(
        userStoppedReception: Bool,
        automaticAnswerAcknowledged: Bool,
        requestInProgress: Bool,
        alreadyAttempted: Bool,
        phoneState: String,
        offhookSequence: Int,
        answerSession: String,
        currentBridgeSession: String
    ) -> Bool {
        !userStoppedReception &&
        automaticAnswerAcknowledged &&
        !requestInProgress &&
        !alreadyAttempted &&
        phoneState == "OFFHOOK" &&
        offhookSequence > 0 &&
        !answerSession.isEmpty &&
        currentBridgeSession == answerSession
    }
}
