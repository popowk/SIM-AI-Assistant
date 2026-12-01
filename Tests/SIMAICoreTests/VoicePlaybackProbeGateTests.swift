import XCTest
@testable import SIMAICore

final class VoicePlaybackProbeGateTests: XCTestCase {
    func testPendingProbeCannotOverlapBeforeTimeout() throws {
        var gate = VoicePlaybackProbeGate()
        let first = try XCTUnwrap(gate.begin(now: 100))
        XCTAssertNil(gate.begin(now: 103))
        XCTAssertNil(gate.begin(now: 107.99))
        let second = try XCTUnwrap(gate.begin(now: 108))
        XCTAssertFalse(gate.complete(first))
        XCTAssertNil(gate.begin(now: 111))
        XCTAssertTrue(gate.complete(second))
        XCTAssertNotNil(gate.begin(now: 111))
    }

    func testCompletedProbeStillRespectsMinimumInterval() throws {
        var gate = VoicePlaybackProbeGate()
        let first = try XCTUnwrap(gate.begin(now: 0))
        XCTAssertTrue(gate.complete(first))
        XCTAssertNil(gate.begin(now: 2.99))
        XCTAssertNotNil(gate.begin(now: 3))
    }

    func testNavigationResetRejectsPreviousCompletion() throws {
        var gate = VoicePlaybackProbeGate()
        let first = try XCTUnwrap(gate.begin(now: 1))
        gate.reset()
        let second = try XCTUnwrap(gate.begin(now: 1.1))
        XCTAssertFalse(gate.complete(first))
        XCTAssertTrue(gate.complete(second))
    }
}
