import XCTest
@testable import SIMAICore

final class NetworkRecoverySignalTests: XCTestCase {
    func testRestorationIsConsumedOnceWhenSafe() {
        var signal = NetworkRecoverySignal()
        signal.observe(available: true)
        XCTAssertFalse(signal.takeIfReady(eligible: true))
        signal.observe(available: false)
        signal.observe(available: true)
        XCTAssertFalse(signal.takeIfReady(eligible: false))
        signal.observe(available: true)
        XCTAssertTrue(signal.takeIfReady(eligible: true))
        XCTAssertFalse(signal.takeIfReady(eligible: true))
    }

    func testSatisfiedPathChangeDoesNotRequireCompleteOutage() {
        var signal = NetworkRecoverySignal()
        signal.observe(available: true, pathChanged: true)
        XCTAssertFalse(signal.takeIfReady(eligible: true))
        signal.observe(available: true, pathChanged: true)
        signal.observe(available: true, pathChanged: true)
        XCTAssertFalse(signal.takeIfReady(eligible: false))
        XCTAssertTrue(signal.takeIfReady(eligible: true))
        XCTAssertFalse(signal.takeIfReady(eligible: true))
        signal.observe(available: true)
        XCTAssertFalse(signal.takeIfReady(eligible: true))
    }

    func testFreshOutageAndAuthenticatedSnapshotDiscardOldHint() {
        var signal = NetworkRecoverySignal()
        signal.observe(available: false)
        signal.observe(available: true)
        signal.observe(available: false)
        XCTAssertFalse(signal.takeIfReady(eligible: true))
        signal.observe(available: true)
        signal.clearPending()
        XCTAssertFalse(signal.takeIfReady(eligible: true))
    }
}
