import XCTest
@testable import SIMAICore

final class AutomaticHangupPolicyTests: XCTestCase {
    private func mayRequest(
        userStopped: Bool = false,
        acknowledged: Bool = true,
        busy: Bool = false,
        attempted: Bool = false,
        state: String = "OFFHOOK",
        sequence: Int = 12,
        answerSession: String = "session-a",
        bridgeSession: String = "session-a"
    ) -> Bool {
        AutomaticHangupPolicy.mayRequest(
            userStoppedReception: userStopped,
            automaticAnswerAcknowledged: acknowledged,
            requestInProgress: busy,
            alreadyAttempted: attempted,
            phoneState: state,
            offhookSequence: sequence,
            answerSession: answerSession,
            currentBridgeSession: bridgeSession
        )
    }

    func testOnlyExactConnectedCallCanAcceptHangupCompletion() {
        func matches(_ state: String, _ session: String, _ sequence: Int) -> Bool {
            AutomaticHangupPolicy.matchesConnectedCall(state: state, session: session,
                sequence: sequence, expectedSession: "session-a", expectedSequence: 12)
        }
        XCTAssertTrue(matches("OFFHOOK", "session-a", 12))
        XCTAssertFalse(matches("IDLE", "session-a", 13))
        XCTAssertFalse(matches("RINGING", "session-a", 14))
        XCTAssertFalse(matches("OFFHOOK", "session-a", 15))
        XCTAssertFalse(matches("OFFHOOK", "session-b", 12))
        XCTAssertFalse(AutomaticHangupPolicy.matchesConnectedCall(state: "OFFHOOK", session: "",
            sequence: 0, expectedSession: "", expectedSequence: 0))
    }

    func testAllowsOnlyAcknowledgedAutomaticAnswerForCurrentOffhookSession() {
        XCTAssertTrue(mayRequest())
    }

    func testManualOrUnacknowledgedPickupCannotTriggerAutomaticHangup() {
        XCTAssertFalse(mayRequest(acknowledged: false))
    }

    func testUserStopAndDuplicateRequestsAreRejected() {
        XCTAssertFalse(mayRequest(userStopped: true))
        XCTAssertFalse(mayRequest(busy: true))
        XCTAssertFalse(mayRequest(attempted: true))
    }

    func testOnlyOffhookWithPositiveSequenceCanBeHungUpAutomatically() {
        XCTAssertFalse(mayRequest(state: "RINGING"))
        XCTAssertFalse(mayRequest(state: "IDLE"))
        XCTAssertFalse(mayRequest(sequence: 0))
        XCTAssertFalse(mayRequest(sequence: -1))
    }

    func testMissingOrDifferentAnswerSessionIsRejected() {
        XCTAssertFalse(mayRequest(answerSession: ""))
        XCTAssertFalse(mayRequest(answerSession: "session-b"))
        XCTAssertFalse(mayRequest(bridgeSession: ""))
    }
}
