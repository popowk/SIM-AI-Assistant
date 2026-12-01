import XCTest
@testable import SIMAICore

final class ManualPickupPolicyTests: XCTestCase {
    private func matches(
        state: String = "OFFHOOK",
        session: String = "ring-a",
        sequence: Int = 11,
        ringSession: String = "ring-a",
        ringSequence: Int = 10,
        automationEnabled: Bool = true,
        voiceStartedForRing: Bool = true,
        automaticAnswerAcknowledged: Bool = false
    ) -> Bool {
        ManualPickupPolicy.isSameTrackedCall(
            state: state,
            session: session,
            sequence: sequence,
            ringSession: ringSession,
            ringSequence: ringSequence,
            automationEnabled: automationEnabled,
            voiceStartedForRing: voiceStartedForRing,
            automaticAnswerAcknowledged: automaticAnswerAcknowledged
        )
    }

    func testAllowsOnlyImmediatelyFollowingOffhookForTrackedRing() {
        XCTAssertTrue(matches())
        XCTAssertTrue(matches(sequence: Int.max, ringSequence: Int.max - 1))
        XCTAssertFalse(matches(sequence: 10))
        XCTAssertFalse(matches(sequence: 12))
    }

    func testRequiresAutomationAndVoiceStartedForThisRing() {
        XCTAssertFalse(matches(automationEnabled: false))
        XCTAssertFalse(matches(voiceStartedForRing: false))
        XCTAssertFalse(matches(automaticAnswerAcknowledged: true))
    }

    func testRequiresSameNonemptySessionAndOffhookState() {
        XCTAssertFalse(matches(state: "RINGING"))
        XCTAssertFalse(matches(state: "IDLE"))
        XCTAssertFalse(matches(session: "ring-b"))
        XCTAssertFalse(matches(ringSession: ""))
    }

    func testRejectsInvalidAndOverflowingRingSequences() {
        XCTAssertFalse(matches(ringSequence: 0))
        XCTAssertFalse(matches(ringSequence: -1))
        XCTAssertFalse(matches(ringSequence: Int.max))
    }
}

final class CallAnswerReplyPolicyTests: XCTestCase {
    private func matches(_ state: String, _ seq: Int, session: String = "a", ring: Int = 10) -> Bool {
        CallAnswerReplyPolicy.matches(state: state, session: session, sequence: seq,
                                      ringSession: "a", ringSequence: ring)
    }

    func testAcceptsOnlyOriginalRingOrImmediatelyFollowingConnection() {
        XCTAssertTrue(matches("RINGING", 10))
        XCTAssertTrue(matches("OFFHOOK", 11))
        XCTAssertFalse(matches("IDLE", 12))
        XCTAssertFalse(matches("RINGING", 13))
        XCTAssertFalse(matches("OFFHOOK", 14))
        XCTAssertFalse(matches("OFFHOOK", 10))
        XCTAssertFalse(matches("RINGING", 10, session: "b"))
    }

    func testRejectsInvalidAndOverflowingSequence() {
        XCTAssertFalse(matches("RINGING", 0, ring: 0))
        XCTAssertFalse(matches("OFFHOOK", Int.max, ring: Int.max))
        XCTAssertTrue(matches("OFFHOOK", Int.max, ring: Int.max - 1))
    }
}
