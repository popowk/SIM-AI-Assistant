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
