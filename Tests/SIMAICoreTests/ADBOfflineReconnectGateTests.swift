import XCTest
import Foundation
@testable import SIMAICore

final class ADBOfflineReconnectGateTests: XCTestCase {
    func testSingleFlightAndCooldownAfterCompletion() throws {
        var gate = ADBOfflineReconnectGate()
        let first = try XCTUnwrap(gate.begin(now: 0))
        XCTAssertNil(gate.begin(now: 1))
        XCTAssertNil(gate.begin(now: 100))
        gate.finish(first, now: 100)
        XCTAssertNil(gate.begin(now: 104.9))
        XCTAssertNotNil(gate.begin(now: 105))
    }

    func testStaleCompletionDoesNotReleaseNewAttempt() throws {
        var gate = ADBOfflineReconnectGate()
        let first = try XCTUnwrap(gate.begin(now: 0))
        gate.finish(first, now: 1)
        let second = try XCTUnwrap(gate.begin(now: 6))
        gate.finish(first, now: 7)
        XCTAssertNil(gate.begin(now: 100))
        gate.finish(second, now: 100)
        XCTAssertNotNil(gate.begin(now: 105))
    }
}
