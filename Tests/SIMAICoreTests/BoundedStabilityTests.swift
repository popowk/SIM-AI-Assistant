import Foundation
import XCTest
@testable import SIMAICore

/// Accelerated fixtures: no network, audio hardware, phone, or wall-clock sleep.
final class BoundedStabilityTests: XCTestCase {
    private struct Snapshot: Encodable {
        struct Event: Encodable {
            let seq: Int
            let state: String
            let at: Int64
        }
        let schema = 1
        let session: String
        let running: Bool
        let state: String
        let seq: Int
        let updatedAt: Int64
        let events: [Event]
    }

    private func snapshot(session: String = "fixture-A", state: String = "IDLE",
                          seq: Int, now: Int64 = 1_000_000,
                          events: [Snapshot.Event] = [], running: Bool = true) throws -> PhoneBridgeSnapshot {
        try JSONDecoder().decode(PhoneBridgeSnapshot.self,
            from: JSONEncoder().encode(Snapshot(session: session, running: running,
                state: state, seq: seq, updatedAt: now, events: events)))
    }

    func testEightHourIdleAndReconnectFixture() throws {
        // Repeated equal-sequence snapshots must not replay history.
        let idle = try snapshot(seq: 4)
        var cursor = PhoneBridgeCursor()
        XCTAssertTrue(cursor.accepts(idle))
        XCTAssertTrue(cursor.consume(idle).isEmpty)
        var replayed = 0
        for _ in 0..<28_800 {
            guard cursor.accepts(idle) else { return XCTFail("Healthy idle rejected") }
            replayed += cursor.consume(idle).count
        }
        XCTAssertEqual(replayed, 0)
        XCTAssertEqual(cursor.lastSequence, 4)

        // Model the production backoff with virtual time for one hour
        // of complete outage. No actual network requests are issued.
        var elapsed: TimeInterval = 0
        var failures = 0
        while elapsed < 3_600 {
            failures += 1
            elapsed += BridgeRetryPolicy.wirelessDelay(after: failures)
        }
        XCTAssertEqual(failures, 722)
        XCTAssertLessThanOrEqual(elapsed, 3_604)
        XCTAssertEqual(BridgeRetryPolicy.adbScanInterval(authorizedDevices: 1, recentlySynced: true), 45)

        let stale = try snapshot(state: "OFFHOOK", seq: 3)
        XCTAssertFalse(cursor.accepts(stale))
        XCTAssertTrue(cursor.consume(stale).isEmpty)
        XCTAssertEqual(cursor.lastSequence, 4)
        XCTAssertTrue(cursor.accepts(idle))
        let restarted = try snapshot(session: "fixture-B", seq: 0)
        XCTAssertTrue(cursor.accepts(restarted))
        XCTAssertTrue(cursor.consume(restarted).isEmpty)
        XCTAssertEqual(cursor.session, "fixture-B")
        XCTAssertEqual(cursor.lastSequence, 0)
    }

    func testOneThousandConsecutiveCallsAndDuplicateSnapshots() throws {
        var cursor = PhoneBridgeCursor()
        var machine = AutoCallStateMachine()
        _ = cursor.consume(try snapshot(seq: 0))
        var answers = 0, opens = 0, closes = 0
        for call in 0..<1_000 {
            for (index, state) in ["RINGING", "OFFHOOK", "IDLE"].enumerated() {
                let seq = call * 3 + index + 1
                let event = Snapshot.Event(seq: seq, state: state, at: Int64(seq * 1_000))
                // Duplicate event and a future sequence must not enter history.
                let future = Snapshot.Event(seq: seq + 100, state: "RINGING", at: Int64(seq * 1_000))
                let response = try snapshot(state: state, seq: seq, events: [event, event, future])
                XCTAssertTrue(cursor.accepts(response))
                XCTAssertEqual(cursor.consume(response).map(\.seq), [seq])
                switch machine.update(state: state, armed: true) {
                case .answerIncoming: answers += 1
                case .openCallAudio: opens += 1
                case .stopCallAudio: closes += 1
                case .none: XCTFail("Expected one transition")
                }
                XCTAssertTrue(cursor.consume(response).isEmpty)
                XCTAssertEqual(machine.update(state: state, armed: true), .none)
            }
        }
        XCTAssertEqual(answers, 1_000)
        XCTAssertEqual(opens, 1_000)
        XCTAssertEqual(closes, 1_000)
        XCTAssertEqual(cursor.lastSequence, 3_000)
    }

    func testUnknownReadinessAndUpdateInterlock() throws {
        var cursor = PhoneBridgeCursor()
        XCTAssertFalse(cursor.accepts(try snapshot(seq: -1)))
        XCTAssertFalse(cursor.accepts(try snapshot(session: "", seq: 1)))
        XCTAssertFalse(cursor.accepts(try snapshot(state: "UNKNOWN", seq: 1)))
        XCTAssertFalse(cursor.accepts(try snapshot(seq: 1, running: false)))
        XCTAssertFalse(cursor.accepts(try snapshot(seq: 1,
            events: Array(repeating: .init(seq: 1, state: "IDLE", at: 1), count: 65))))
        let current = try snapshot(seq: 1)
        XCTAssertTrue(current.isFresh(referenceMilliseconds: 1_000_001))
        XCTAssertFalse(current.isFresh(referenceMilliseconds: 1_020_001, maxAgeMilliseconds: 20_000))
        _ = cursor.consume(current)
        for state in ["RINGING", "OFFHOOK", "未连接"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true,
                state: state, connected: true, snapshotAge: 0))
        }
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true,
            state: "IDLE", connected: false, snapshotAge: 0))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true,
            state: "IDLE", connected: true, snapshotAge: nil))
        XCTAssertFalse(PhoneTransportReadiness.ready(wifi: true, adbAuthorized: true,
            authenticatedWiFi: true, shizukuAuthorized: true, shizukuAudioReady: false))
        XCTAssertFalse(PhoneTransportReadiness.ready(wifi: true, adbAuthorized: true,
            authenticatedWiFi: false, shizukuAuthorized: true, shizukuAudioReady: true))
        XCTAssertTrue(PhoneTransportReadiness.ready(wifi: true, adbAuthorized: false,
            authenticatedWiFi: true, shizukuAuthorized: true, shizukuAudioReady: true))
        XCTAssertFalse(PhoneTransportReadiness.ready(wifi: false, adbAuthorized: false,
            authenticatedWiFi: true, shizukuAuthorized: true, shizukuAudioReady: true))
    }

    func testRepeatedCachedIdleCannotAuthorizeRestart() throws {
        var cursor = PhoneBridgeCursor()
        let idle = try snapshot(seq: 4, now: 1_000_000)
        XCTAssertFalse(cursor.advancesHeartbeat(idle))
        _ = cursor.consume(idle)
        for _ in 0..<100 {
            XCTAssertFalse(cursor.advancesHeartbeat(idle))
            _ = cursor.consume(idle)
        }
        let older = try snapshot(seq: 4, now: 999_999)
        XCTAssertFalse(cursor.advancesHeartbeat(older))
        _ = cursor.consume(older)
        XCTAssertEqual(cursor.lastUpdatedAt, 1_000_000)
        let newIdle = try snapshot(seq: 4, now: 1_001_000)
        XCTAssertTrue(cursor.advancesHeartbeat(newIdle))
        _ = cursor.consume(newIdle)
        XCTAssertFalse(cursor.advancesHeartbeat(newIdle))
        let restarted = try snapshot(session: "fixture-B", seq: 0, now: 1_002_000)
        XCTAssertFalse(cursor.advancesHeartbeat(restarted))
        _ = cursor.consume(restarted)
        XCTAssertTrue(cursor.advancesHeartbeat(try snapshot(session: "fixture-B", seq: 0, now: 1_003_000)))
    }

}
