import XCTest
@testable import SIMAICore

final class ManualCallTerminationTests: XCTestCase {
    func testOnlyObservedRingOrConnectedCallCanTerminate() {
        XCTAssertNil(ManualCallTermination(state: "IDLE", session: "phone", sequence: 1))
        XCTAssertNil(ManualCallTermination(state: "OFFHOOK", session: "", sequence: 1))
        XCTAssertNil(ManualCallTermination(state: "RINGING", session: "phone", sequence: 0))
        XCTAssertNotNil(ManualCallTermination(state: "RINGING", session: "phone", sequence: 1))
        XCTAssertNotNil(ManualCallTermination(state: "OFFHOOK", session: "phone", sequence: 2))
    }

    func testOldRejectCannotBecomeHangupOrTargetNextCall() throws {
        let request = try XCTUnwrap(ManualCallTermination(state: "RINGING", session: "phone", sequence: 12))
        XCTAssertTrue(request.matches(state: "RINGING", session: "phone", sequence: 12))
        XCTAssertFalse(request.matches(state: "OFFHOOK", session: "phone", sequence: 13))
        XCTAssertFalse(request.matches(state: "IDLE", session: "phone", sequence: 14))
        XCTAssertFalse(request.matches(state: "RINGING", session: "phone", sequence: 15))
        XCTAssertFalse(request.matches(state: "RINGING", session: "new", sequence: 12))
    }

    func testRetryHasDistinctIdentityEvenForSameCall() throws {
        let first = try XCTUnwrap(ManualCallTermination(state: "OFFHOOK", session: "phone", sequence: 2))
        let retry = try XCTUnwrap(ManualCallTermination(state: "OFFHOOK", session: "phone", sequence: 2))
        XCTAssertNotEqual(first, retry)
        XCTAssertTrue(first.matches(state: retry.state, session: retry.session, sequence: retry.sequence))
    }
}
