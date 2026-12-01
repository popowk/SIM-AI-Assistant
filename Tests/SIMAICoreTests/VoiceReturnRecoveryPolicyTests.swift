import XCTest
@testable import SIMAICore

final class VoiceReturnRecoveryPolicyTests: XCTestCase {
    private func permits(pending: Bool = true, requested: Bool = true,
                         acknowledged: Bool = true, sameCall: Bool = true,
                         connected: Bool = true, active: Bool = true,
                         stopped: Bool = false, rebuilding: Bool = false,
                         monitorReady: Bool = true, routeReady: Bool = true) -> Bool {
        VoiceReturnRecoveryPolicy.canResume(
            pending: pending, automaticAudioRequested: requested, acknowledged: acknowledged,
            sameCall: sameCall, connected: connected, active: active, stopped: stopped,
            rebuilding: rebuilding, monitorReady: monitorReady, routeReady: routeReady)
    }

    func testOnlyResumesOnceAllReadinessConditionsAreMet() {
        XCTAssertFalse(permits(routeReady: false))
        XCTAssertFalse(permits(monitorReady: false))
        XCTAssertFalse(permits(rebuilding: true))
        XCTAssertTrue(permits())
    }

    func testNeverResumesForAnUnownedEndedOrStoppedCall() {
        XCTAssertFalse(permits(pending: false))
        XCTAssertFalse(permits(requested: false))
        XCTAssertFalse(permits(acknowledged: false))
        XCTAssertFalse(permits(sameCall: false))
        XCTAssertFalse(permits(connected: false))
        XCTAssertFalse(permits(active: false))
        XCTAssertFalse(permits(stopped: true))
    }
}
