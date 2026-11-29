import XCTest
@testable import SIMAICore

final class PCMUplinkAckTrackerTests: XCTestCase {
    func testAcknowledgmentHeaderAndMonotonicity() {
        var bytes = [UInt8](repeating: 0, count: 652)
        bytes[10] = 1; bytes[11] = 2
        XCTAssertEqual(PCMUplinkAckTracker.acknowledgedFrames(bytes), 258)
        XCTAssertNil(PCMUplinkAckTracker.acknowledgedFrames(Array(bytes.dropLast())))
        var tracker = PCMUplinkAckTracker()
        XCTAssertNil(tracker.last)
        XCTAssertTrue(tracker.observe(0))
        XCTAssertTrue(tracker.observe(258))
        XCTAssertTrue(tracker.observe(258))
        XCTAssertFalse(tracker.observe(257))
        XCTAssertFalse(tracker.observe(40_001))
        XCTAssertEqual(tracker.last, 258)
        XCTAssertEqual(PhoneAudioProtocol.handshakeStatus("OK3"), "OK3")
    }
}
