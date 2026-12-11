import XCTest
@testable import SIMAICore

final class AutomaticUpdatePolicyTests: XCTestCase {
    func testDefaultsDoNotInstall() {
        XCTAssertEqual(AutomaticUpdatePolicy.selected(nil), .check)
        XCTAssertEqual(AutomaticUpdatePolicy.selected("unknown"), .check)
        XCTAssertEqual(AutomaticUpdatePolicy.selected("install"), .install)
    }
    func testOfflineInstallModeStillDiscoversUpdatesWithoutInstalling() {
        XCTAssertEqual(AutomaticUpdatePolicy.install.action(due: true, busy: false, freshIdle: false), .check)
        XCTAssertEqual(AutomaticUpdatePolicy.install.action(due: true, busy: false, freshIdle: true), .install)
        XCTAssertEqual(AutomaticUpdatePolicy.check.action(due: true, busy: false, freshIdle: true), .check)
        for mode in AutomaticUpdatePolicy.allCases {
            XCTAssertEqual(mode.action(due: false, busy: false, freshIdle: true), .none)
            XCTAssertEqual(mode.action(due: true, busy: true, freshIdle: true), .none)
        }
        XCTAssertEqual(AutomaticUpdatePolicy.off.action(due: true, busy: false, freshIdle: false), .none)
    }

    func testDeferredInstallRechecksInFiveMinutesOnlyWhenUpdateExists() {
        XCTAssertEqual(AutomaticUpdatePolicy.install.nextCheckInterval(updateAvailable: true), 300)
        XCTAssertEqual(AutomaticUpdatePolicy.install.nextCheckInterval(updateAvailable: false), 86400)
        XCTAssertEqual(AutomaticUpdatePolicy.check.nextCheckInterval(updateAvailable: true), 86400)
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
