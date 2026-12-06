import Foundation
import XCTest
@testable import SIMAICore

final class DownloadRecoveryAndLateNumberTests: XCTestCase {
    func testVerifiedFallbackIsPreferredOnlyWithinOperation() {
        let bases = DownloadSource.domestic.assetBases()
        var order = DownloadAttemptOrder(bases)
        XCTAssertEqual(order.endpoints, bases)
        order.verified(bases[1])
        XCTAssertEqual(order.endpoints, [bases[1], bases[0]])
        order.verified(URL(string: "https://example.invalid/")!)
        XCTAssertEqual(order.endpoints, [bases[1], bases[0]])
        XCTAssertEqual(DownloadAttemptOrder(bases).endpoints, bases)
    }

    func testLateNumberMustMatchExactConnectedCall() {
        let session = UUID().uuidString
        func candidate(_ sessionID: String, _ sequence: Int, _ value: String?) -> String? {
            CallRecordNumber.lateNumber(value, session: sessionID, sequence: sequence,
                                       archiveSession: session, archiveSequence: 7)
        }
        XCTAssertEqual(candidate(session, 7, "+8613800138000"), "+8613800138000")
        XCTAssertNil(candidate(UUID().uuidString, 7, "12345"))
        XCTAssertNil(candidate(session, 8, "12345"))
        XCTAssertNil(candidate(session, 6, "12345"))
        XCTAssertNil(candidate(session, 0, "12345"))
        XCTAssertNil(candidate(session, 7, "unknown"))
    }
}
