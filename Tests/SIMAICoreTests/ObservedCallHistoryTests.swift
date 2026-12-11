import Foundation
import XCTest
@testable import SIMAICore

final class ObservedCallHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func snapshot(_ state: String, _ seq: Int, number: String? = nil, session: String = "one") -> PhoneBridgeSnapshot {
        PhoneBridgeSnapshot(schema: 1, session: session, running: true, state: state, seq: seq,
            events: [], updatedAt: Int64(now.timeIntervalSince1970 * 1000), callerNumber: number)
    }
    func testRepeatedSnapshotAndLateNumber() throws {
        var t = ObservedCallTracker()
        XCTAssertTrue(t.observe(snapshot("RINGING", 4), events: [], now: now).isEmpty)
        XCTAssertTrue(t.observe(snapshot("RINGING", 4, number: "12345"), events: [], now: now).isEmpty)
        XCTAssertTrue(t.observe(snapshot("OFFHOOK", 5), events: [], now: now.addingTimeInterval(2)).isEmpty)
        let result = t.observe(snapshot("IDLE", 6), events: [], now: now.addingTimeInterval(12))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.number, "12345")
        XCTAssertEqual(result.first?.outcome, .answered)
        XCTAssertEqual(result.first?.seconds, 10)
        XCTAssertTrue(t.observe(snapshot("IDLE", 6), events: [], now: now).isEmpty)
    }
    func testMissingTransitionOrRestartCannotClaimMissedCall() {
        var t = ObservedCallTracker()
        _ = t.observe(snapshot("RINGING", 4, number: "12345"), events: [], now: now)
        XCTAssertEqual(t.observe(snapshot("IDLE", 7), events: [], now: now).first?.outcome, .uncertain)
        _ = t.observe(snapshot("RINGING", 8), events: [], now: now)
        XCTAssertEqual(t.observe(snapshot("IDLE", 1, session: "two"), events: [], now: now).first?.outcome, .uncertain)
    }
    func testEnablingHistoryMidSessionDoesNotReplayBufferedCalls() {
        var t = ObservedCallTracker()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let buffered = [PhoneBridgeEvent(seq: 2, state: "RINGING", at: ms - 2000),
                        PhoneBridgeEvent(seq: 3, state: "IDLE", at: ms - 1000)]
        XCTAssertTrue(t.observe(snapshot("IDLE", 3), events: buffered, now: now).isEmpty)
        XCTAssertTrue(t.observe(snapshot("RINGING", 4, number: "12345"), events: [], now: now).isEmpty)
        XCTAssertEqual(t.observe(snapshot("IDLE", 5), events: [], now: now).first?.number, "12345")
    }

    func testRestartIgnoresBufferedCallsAndClosesPreviousAsUncertain() {
        var t = ObservedCallTracker()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        _ = t.observe(snapshot("RINGING", 4, number: "12345"), events: [], now: now)
        let buffered = [PhoneBridgeEvent(seq: 2, state: "RINGING", at: ms - 2000),
                        PhoneBridgeEvent(seq: 3, state: "IDLE", at: ms - 1000)]
        let result = t.observe(snapshot("IDLE", 3, session: "two"), events: buffered, now: now)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.outcome, .uncertain)
        XCTAssertEqual(result.first?.number, "12345")
    }

    func testRegressedSnapshotCannotModifyActiveCall() {
        var t = ObservedCallTracker()
        _ = t.observe(snapshot("RINGING", 4, number: "12345"), events: [], now: now)
        _ = t.observe(snapshot("OFFHOOK", 5), events: [], now: now)
        XCTAssertTrue(t.observe(snapshot("RINGING", 3, number: "67890"), events: [], now: now).isEmpty)
        let result = t.observe(snapshot("IDLE", 6), events: [], now: now)
        XCTAssertEqual(result.first?.number, "12345")
        XCTAssertEqual(result.first?.outcome, .answered)
    }

    func testAnonymousBatchedHistoryDoesNotBorrowCurrentCallerNumber() {
        var t = ObservedCallTracker()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        _ = t.observe(snapshot("IDLE", 1), events: [], now: now)
        let events = [PhoneBridgeEvent(seq: 2, state: "RINGING", at: ms),
                      PhoneBridgeEvent(seq: 3, state: "IDLE", at: ms+1000)]
        let calls = t.observe(snapshot("RINGING", 4, number: "12345"), events: events, now: now)
        XCTAssertEqual(calls.first?.outcome, .unanswered)
        XCTAssertNil(calls.first?.number)
    }
}
