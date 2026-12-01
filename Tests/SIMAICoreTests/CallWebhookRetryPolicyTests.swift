import XCTest
@testable import SIMAICore

final class CallWebhookRetryPolicyTests: XCTestCase {
    func testNeverResendConfirmedOrAmbiguousDelivery() {
        XCTAssertTrue(CallWebhookRetryPolicy.mayAttempt(state: nil, attempts: 0))
        XCTAssertTrue(CallWebhookRetryPolicy.mayAttempt(state: "pending", attempts: 2))
        for state in ["confirmed", "sending", "uncertain", "unknown"] {
            XCTAssertFalse(CallWebhookRetryPolicy.mayAttempt(state: state, attempts: 0))
        }
        XCTAssertFalse(CallWebhookRetryPolicy.mayAttempt(state: "pending", attempts: 48))
    }
    func testBoundedBackoff() {
        XCTAssertEqual(CallWebhookRetryPolicy.delay(after: 1), 60)
        XCTAssertEqual(CallWebhookRetryPolicy.delay(after: 2), 120)
        XCTAssertEqual(CallWebhookRetryPolicy.delay(after: 100), 1800)
    }
}
