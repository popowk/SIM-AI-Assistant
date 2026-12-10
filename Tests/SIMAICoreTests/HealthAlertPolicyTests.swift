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
    func testTransientFaultAndReset() {
        var policy = HealthAlertPolicy()
        XCTAssertNil(policy.observe("AUDIO", now: 1))
        XCTAssertNil(policy.observe(nil, now: 10))
        XCTAssertNil(policy.observe(nil, now: 40))
        policy.reset()
        XCTAssertNil(policy.observe("AUDIO", now: 50))
    }
}
