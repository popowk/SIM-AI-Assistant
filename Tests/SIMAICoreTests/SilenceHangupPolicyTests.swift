import XCTest
@testable import SIMAICore

final class SilenceHangupPolicyTests: XCTestCase {
    func testSupportedDurations() {
        for value in 0...5 { XCTAssertEqual(SilenceHangupPolicy.normalized(value), value) }
    }
    func testLegacyAndInvalidDurationsDisableHangup() {
        for value in [-1, 6, 10, 60, Int.max] {
            XCTAssertEqual(SilenceHangupPolicy.normalized(value), 0)
        }
    }
}
