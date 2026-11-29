import XCTest
@testable import SIMAICore

final class LocalPickupPolicyTests: XCTestCase {
    func testOnlySameRingCanStartLocalReception() {
        XCTAssertTrue(LocalPickupPolicy.matchesRing(session: "a", sequence: 2, ringSession: "a", ringSequence: 2))
        XCTAssertTrue(LocalPickupPolicy.matchesConnectedCall(session: "a", sequence: 3, ringSession: "a", ringSequence: 2))
        XCTAssertFalse(LocalPickupPolicy.matchesConnectedCall(session: "b", sequence: 3, ringSession: "a", ringSequence: 2))
        XCTAssertFalse(LocalPickupPolicy.matchesConnectedCall(session: "a", sequence: 4, ringSession: "a", ringSequence: 2))
        XCTAssertFalse(LocalPickupPolicy.matchesConnectedCall(session: "", sequence: 1, ringSession: "", ringSequence: 0))
        XCTAssertFalse(LocalPickupPolicy.matchesConnectedCall(session: "a", sequence: Int.max, ringSession: "a", ringSequence: Int.max))
    }
}
