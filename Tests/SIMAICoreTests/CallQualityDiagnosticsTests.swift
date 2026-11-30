import Foundation
import XCTest
@testable import SIMAICore

final class CallQualityDiagnosticsTests: XCTestCase {
    func testBoundedTimingAndNumericAllowlist() {
        XCTAssertEqual(CallQualityDiagnostics.milliseconds(from: 10, to: 10.61), 610)
        XCTAssertNil(CallQualityDiagnostics.milliseconds(from: nil, to: 10))
        XCTAssertNil(CallQualityDiagnostics.milliseconds(from: 11, to: 10))
        XCTAssertNil(CallQualityDiagnostics.milliseconds(from: 0, to: .infinity))
        XCTAssertEqual(CallQualityDiagnostics.numericFields([
            "callerFrames": 1603, "assistantFrames": -1, "transcript": "private",
            "uplinkAckAcceptedFrames": 1600, "callerFirstFrameOffsetMs": NSNull()
        ]), ["callerFrames": "1603", "uplinkAckAcceptedFrames": "1600"])
    }
    func testMismatchMustPersistAndWarnOnlyOnce() {
        var t = CallStateMismatchTracker()
        func observe(_ time: Double, _ actual: String = "IDLE", _ sequence: Int = 4) -> Bool {
            t.observe(session: "s", sequence: sequence, cached: "OFFHOOK", actual: actual, fresh: true, now: time)
        }
        XCTAssertFalse(observe(10))
        XCTAssertFalse(observe(11))
        XCTAssertTrue(observe(12))
        XCTAssertFalse(observe(13))
        XCTAssertFalse(observe(14, "OFFHOOK"))
        XCTAssertFalse(observe(15))
        XCTAssertFalse(observe(16, "IDLE", 5))
        XCTAssertTrue(observe(18, "IDLE", 5))
    }
    func testPhoneEventDurationRequiresAdjacentStatesInSameSession() throws {
        let data = Data(#"{"schema":1,"session":"s","running":true,"seq":5,"state":"IDLE","events":[{"seq":4,"state":"OFFHOOK","at":10000},{"seq":5,"state":"IDLE","at":42669}]}"#.utf8)
        let snapshot = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
        XCTAssertEqual(CallQualityDiagnostics.phoneConnectedDurationMs(originalSession: "s", originalSequence: 4,
            snapshot: snapshot), 32669)
        XCTAssertNil(CallQualityDiagnostics.phoneConnectedDurationMs(originalSession: "other", originalSequence: 4,
            snapshot: snapshot))
        XCTAssertNil(CallQualityDiagnostics.phoneConnectedDurationMs(originalSession: "s", originalSequence: 3,
            snapshot: snapshot))
    }

    func testCloseConfirmationRequiresOriginalEvent() throws {
        func snapshot(_ session: String, _ seq: Int, _ state: String) throws -> PhoneBridgeSnapshot {
            let data = try JSONSerialization.data(withJSONObject: [
                "schema": 1, "session": session, "running": true,
                "seq": seq, "state": state, "events": []
            ] as [String: Any])
            let decoded = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
            XCTAssertEqual(decoded.session, session)
            XCTAssertEqual(decoded.seq, seq)
            return decoded
        }
        XCTAssertEqual(CallQualityDiagnostics.closeResolution(originalSession: "s", originalSequence: 4,
            snapshot: try snapshot("s", 5, "IDLE"), elapsed: 1), .normalEnd)
        XCTAssertEqual(CallQualityDiagnostics.closeResolution(originalSession: "s", originalSequence: 4,
            snapshot: try snapshot("s", 4, "OFFHOOK"), elapsed: 1), .pending)
        XCTAssertEqual(CallQualityDiagnostics.closeResolution(originalSession: "s", originalSequence: 4,
            snapshot: try snapshot("s", 4, "OFFHOOK"), elapsed: 4), .stillConnected)
        XCTAssertEqual(CallQualityDiagnostics.closeResolution(originalSession: "s", originalSequence: 4,
            snapshot: try snapshot("new", 5, "IDLE"), elapsed: 1), .unknown)
    }
}
