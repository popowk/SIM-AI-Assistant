import XCTest
@testable import SIMAICore

final class AutomaticUpdatePolicyTests: XCTestCase {
    func testDefaultsDoNotInstall() {
        XCTAssertEqual(AutomaticUpdatePolicy.selected(nil), .check)
        XCTAssertEqual(AutomaticUpdatePolicy.selected("unknown"), .check)
        XCTAssertEqual(AutomaticUpdatePolicy.selected("install"), .install)
    }
    func testInstallationRequiresFreshIdle() {
        XCTAssertFalse(AutomaticUpdatePolicy.install.shouldRun(due: true, busy: false, freshIdle: false))
        XCTAssertTrue(AutomaticUpdatePolicy.install.shouldRun(due: true, busy: false, freshIdle: true))
        XCTAssertTrue(AutomaticUpdatePolicy.check.shouldRun(due: true, busy: false, freshIdle: false))
        for mode in AutomaticUpdatePolicy.allCases {
            XCTAssertFalse(mode.shouldRun(due: false, busy: false, freshIdle: true))
            XCTAssertFalse(mode.shouldRun(due: true, busy: true, freshIdle: true))
        }
        XCTAssertFalse(AutomaticUpdatePolicy.off.shouldRun(due: true, busy: false, freshIdle: true))
    }
}
