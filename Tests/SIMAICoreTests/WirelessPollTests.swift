import XCTest
@testable import SIMAICore

final class WirelessPollTests: XCTestCase {
    func testTimeoutConsumesRetryIntervalButAuthStillWaits() {
        XCTAssertEqual(BridgeRetryPolicy.statusTimeout, 5)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 15, failures: 9, rejected: false), 15)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 10.1, failures: 1, rejected: false), 11)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 12, failures: 9, rejected: false), 15)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 15, failures: 9, rejected: true), 30)
    }

    func testThreeMinuteBlackoutDoesNotStackRetryDelays() {
        var now: TimeInterval = 0
        var attempts = 0
        while now < 180 && attempts < 200 {
            attempts += 1
            now = BridgeRetryPolicy.nextWirelessPoll(start: now,
                now: now + BridgeRetryPolicy.statusTimeout, failures: attempts, rejected: false)
        }
        XCTAssertEqual(attempts, 36)
        XCTAssertEqual(now, 180)
    }
}
