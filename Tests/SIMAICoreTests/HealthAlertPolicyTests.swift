import XCTest
@testable import SIMAICore

final class HealthAlertPolicyTests: XCTestCase {
    func testDebounceAndOneAlertPerTransition() {
        var policy = HealthAlertPolicy()
        XCTAssertNil(policy.observe("PHONE", now: 0))
        XCTAssertNil(policy.observe("PHONE", now: 29))
        XCTAssertEqual(policy.observe("PHONE", now: 30), "PHONE")
        XCTAssertNil(policy.observe("PHONE", now: 500))
        XCTAssertNil(policy.observe(nil, now: 501))
        XCTAssertNil(policy.observe(nil, now: 515))
        XCTAssertEqual(policy.observe(nil, now: 516), "RECOVERED")
        XCTAssertNil(policy.observe(nil, now: 800))
    }
    func testPauseDoesNotCountUnobservedTimeOrRepeatAlert() {
        var policy = HealthAlertPolicy()
        XCTAssertNil(policy.observe("PHONE", now: 10))
        XCTAssertNil(policy.observe("PHONE", now: 30))
        policy.pause()
        XCTAssertNil(policy.observe("PHONE", now: 100))
        XCTAssertNil(policy.observe("PHONE", now: 129))
        XCTAssertEqual(policy.observe("PHONE", now: 130), "PHONE")
        policy.pause()
        XCTAssertNil(policy.observe("PHONE", now: 200))
        XCTAssertNil(policy.observe(nil, now: 201))
        policy.pause()
        XCTAssertNil(policy.observe(nil, now: 300))
        XCTAssertNil(policy.observe(nil, now: 314))
        XCTAssertEqual(policy.observe(nil, now: 315), "RECOVERED")
    }

    func testInvalidAndReversedTimeRestartDebounce() {
        var policy = HealthAlertPolicy()
        XCTAssertNil(policy.observe("AUDIO", now: 100))
        XCTAssertNil(policy.observe("AUDIO", now: .infinity))
        XCTAssertNil(policy.observe("AUDIO", now: 200))
        XCTAssertNil(policy.observe("AUDIO", now: 20))
        XCTAssertNil(policy.observe("AUDIO", now: 49))
        XCTAssertEqual(policy.observe("AUDIO", now: 50), "AUDIO")
    }

    func testTransientFaultAndReset() {
        var policy = HealthAlertPolicy()
        XCTAssertNil(policy.observe("AUDIO", now: 1))
        XCTAssertNil(policy.observe(nil, now: 10))
        XCTAssertNil(policy.observe(nil, now: 40))
        policy.reset()
        XCTAssertNil(policy.observe("AUDIO", now: 50))
    }
}

extension HealthAlertPolicyTests {
    func testMissingCredentialsDoNotConsumeAlertOrIssueSpuriousRecovery() {
        var policy = HealthAlertPolicy()
        var loads = 0
        func unavailable() -> Bool { loads += 1; return false }
        XCTAssertNil(policy.observe("PHONE", now: 0, prepare: unavailable))
        XCTAssertNil(policy.observe("PHONE", now: 30, prepare: unavailable))
        XCTAssertEqual(loads, 1)
        XCTAssertNil(policy.observe(nil, now: 31))
        XCTAssertNil(policy.observe(nil, now: 50))
        XCTAssertNil(policy.observe("PHONE", now: 60))
        XCTAssertNil(policy.observe("PHONE", now: 90, prepare: unavailable))
        XCTAssertNil(policy.observe("PHONE", now: 95))
        XCTAssertEqual(policy.observe("PHONE", now: 125), "PHONE")
        XCTAssertNil(policy.observe("PHONE", now: 200, prepare: unavailable))
        XCTAssertEqual(loads, 2)
        XCTAssertNil(policy.observe(nil, now: 210))
        XCTAssertNil(policy.observe(nil, now: 225, prepare: unavailable))
        XCTAssertNil(policy.observe(nil, now: 230))
        XCTAssertEqual(policy.observe(nil, now: 245), "RECOVERED")
    }
}
