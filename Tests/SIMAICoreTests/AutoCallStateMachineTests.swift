import XCTest
@testable import SIMAICore

final class AutoCallStateMachineTests: XCTestCase {
    func testUnarmedEventsNeverAnswerOrOpenAudio() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "RINGING", armed: false), .none)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: false), .none)
        // A connected state without an observed ring or explicit answer
        // command must not start the call audio stream.
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .none)
    }

    func testArmedRingAnswersOnceAndOffhookOpensAudioOnce() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .none)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .openCallAudio)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .none)
    }

    func testIdleStopsOnlyAnOpenedAudioSessionAndResetsRingGuard() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .openCallAudio)
        XCTAssertEqual(machine.update(state: "IDLE", armed: true), .stopCallAudio)
        XCTAssertEqual(machine.update(state: "IDLE", armed: true), .none)
        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
    }

    func testIdleBeforeOffhookDoesNotEmitStopAudio() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
        XCTAssertEqual(machine.update(state: "IDLE", armed: true), .none)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .none)
        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
    }

    func testExplicitExternalAnswerAllowsOffhookToOpenAudio() {
        var machine = AutoCallStateMachine()

        machine.markAnswerAttempted()
        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .none)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .openCallAudio)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .none)
        XCTAssertEqual(machine.update(state: "IDLE", armed: true), .stopCallAudio)
    }

    func testResetClearsAnswerAndAudioState() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .openCallAudio)
        machine.reset()

        XCTAssertEqual(machine.update(state: "OFFHOOK", armed: true), .none)
        XCTAssertEqual(machine.update(state: "RINGING", armed: true), .answerIncoming)
    }

    func testUnknownStatesDoNotTriggerActions() {
        var machine = AutoCallStateMachine()

        XCTAssertEqual(machine.update(state: "CONNECTING", armed: true), .none)
        XCTAssertEqual(machine.update(state: "DISCONNECTED", armed: true), .none)
        XCTAssertEqual(machine.update(state: "", armed: true), .none)
    }
}
