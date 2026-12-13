import XCTest
@testable import SIMAICore

final class WiFiDiscoveryCandidateTests: XCTestCase {
    func testOnlyMatchingPinCanBeDiscovered() {
        let pin = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
        let a = WiFiDiscoveryCandidate(host: "192.168.1.20", pin: pin)!
        let b = WiFiDiscoveryCandidate(host: "192.168.1.21", pin: other)!
        XCTAssertEqual(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: "", failed: false, candidates: [b, a]), a.host)
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: "", failed: true, candidates: [b]))
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: "192.168.1.10", failed: false, candidates: [a]))
        XCTAssertEqual(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: "192.168.1.10", failed: true, candidates: [a]), a.host)
    }
    func testWirelessSnapshotSequenceRejectsRollbackAndAllowsRestart() {
        XCTAssertFalse(BridgeRetryPolicy.acceptsWirelessSequence(
            session: "a", sequence: 9, previousSession: "a", previousSequence: 10))
        XCTAssertTrue(BridgeRetryPolicy.acceptsWirelessSequence(
            session: "a", sequence: 10, previousSession: "a", previousSequence: 10))
        XCTAssertTrue(BridgeRetryPolicy.acceptsWirelessSequence(
            session: "a", sequence: 11, previousSession: "a", previousSequence: 10))
        XCTAssertTrue(BridgeRetryPolicy.acceptsWirelessSequence(
            session: "b", sequence: 0, previousSession: "a", previousSequence: 10))
        XCTAssertFalse(BridgeRetryPolicy.acceptsWirelessSequence(
            session: "b", sequence: -1, previousSession: "a", previousSequence: 10))
    }

    func testWirelessRetryRemainsResponsiveAndBounded() {
        XCTAssertEqual(BridgeRetryPolicy.wirelessDelay(after: 0), 1)
        XCTAssertEqual(BridgeRetryPolicy.wirelessDelay(after: 1), 1)
        XCTAssertEqual(BridgeRetryPolicy.wirelessDelay(after: 2), 2)
        XCTAssertEqual(BridgeRetryPolicy.wirelessDelay(after: 5), 5)
        XCTAssertEqual(BridgeRetryPolicy.wirelessDelay(after: Int.max), 5)
    }

    func testAddressChangeAfterDisconnectRetainsOriginalPin() throws {
        let pin = String(repeating: "a", count: 64)
        let old = try XCTUnwrap(WiFiDiscoveryCandidate(host: "192.168.1.20", pin: pin))
        let moved = try XCTUnwrap(WiFiDiscoveryCandidate(host: "192.168.2.40", pin: pin))
        let stranger = try XCTUnwrap(WiFiDiscoveryCandidate(host: "192.168.2.10", pin: String(repeating: "b", count: 64)))
        XCTAssertEqual(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: old.host,
            failed: true, candidates: [old, moved, stranger]), moved.host)
        XCTAssertEqual(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: old.host,
            failed: true, candidates: [moved, stranger]), moved.host)
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: old.host,
            failed: true, candidates: [stranger]))
    }

    func testFailedHintCanReturnToLastVerifiedAddressWithoutBonjour() {
        let pin = String(repeating: "a", count: 64)
        let verified = "192.168.1.20"
        let failedHint = "192.168.2.40"
        XCTAssertEqual(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: failedHint,
            failed: true, candidates: [], lastVerifiedHost: verified), verified)
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: verified,
            failed: true, candidates: [], lastVerifiedHost: verified))
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: failedHint,
            failed: false, candidates: [], lastVerifiedHost: verified))
        XCTAssertNil(WiFiDiscoveryCandidate.nextHost(trustedPin: pin, current: failedHint,
            failed: true, candidates: [], lastVerifiedHost: "127.0.0.1"))
    }

    func testRejectInvalidDiscovery() {
        XCTAssertNil(WiFiDiscoveryCandidate(host: "127.0.0.1", pin: String(repeating: "a", count: 64)))
        XCTAssertNil(WiFiDiscoveryCandidate(host: "192.168.1.10", pin: "invalid"))
    }
}
