import XCTest
@testable import SIMAICore

final class CompanionVersionStatusTests: XCTestCase {
    func testCompareBuildNotVersionString() {
        let old = CompanionVersionStatus(name: "0.3.99", code: 53)
        let current = CompanionVersionStatus(name: "0.3.49", code: 54)
        let newer = CompanionVersionStatus(name: "0.3.1", code: 55)
        XCTAssertEqual(CompanionVersionStatus.action(installed: old, absent: false, bundledCode: 54), .update)
        XCTAssertEqual(CompanionVersionStatus.action(installed: current, absent: false, bundledCode: 54), .current)
        XCTAssertEqual(CompanionVersionStatus.action(installed: newer, absent: false, bundledCode: 54), .newer)
        XCTAssertEqual(CompanionVersionStatus.parseLabel("v0.3.49 (Build 54)"), current)
    }

    func testUnknownIsNotAbsent() {
        XCTAssertNil(CompanionVersionStatus.parseLabel("版本未确认"))
        XCTAssertNil(CompanionVersionStatus.parseLabel("v0.3.49 (Build ?)"))
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: false, bundledCode: 54), .unknown)
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: true, bundledCode: 54), .install)
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: true, bundledCode: nil), .unknown)
    }

    func testCallAndUpdateMutualExclusion() {
        for state in ["RINGING", "OFFHOOK"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: state, audioActive: false, audioStarting: false, answering: false, installing: false, updating: false))
        }
        XCTAssertTrue(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: false, updating: true))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: true, answering: false, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: true, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: true, updating: false))
    }

    func testReplacementRequiresFreshIdleDuringMonitoring() {
        XCTAssertTrue(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: 1))
        for state in ["RINGING", "OFFHOOK", "未连接"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: state, connected: true, snapshotAge: 1))
        }
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: 4))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: false, snapshotAge: 1))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: nil))
    }
}
