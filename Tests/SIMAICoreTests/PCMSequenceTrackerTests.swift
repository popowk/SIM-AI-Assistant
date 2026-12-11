import XCTest
@testable import SIMAICore

final class PCMSequenceTrackerTests: XCTestCase {
    func testNetworkByteOrder() {
        var bytes = [UInt8](repeating: 0, count: 648)
        bytes[2] = 1; bytes[3] = 2; bytes[6] = 3; bytes[7] = 4
        let header = PCMSequenceTracker.header(bytes)
        XCTAssertEqual(header?.sequence, 258)
        XCTAssertEqual(header?.elapsedMs, 772)
        XCTAssertNil(PCMSequenceTracker.header(Array(bytes.dropLast())))
    }
    func testV3HeaderWithoutRepackingAndStrictPacketSize() {
        var bytes = [UInt8](repeating: 0, count: PCMUplinkAckTracker.packetBytes)
        bytes[2] = 1; bytes[3] = 2
        bytes[6] = 3; bytes[7] = 4
        bytes[11] = 99; bytes[12] = 255
        let header = PCMSequenceTracker.header(bytes, protocolVersion: 3)
        XCTAssertEqual(header?.sequence, 258)
        XCTAssertEqual(header?.elapsedMs, 772)
        XCTAssertEqual(PCMUplinkAckTracker.acknowledgedFrames(bytes), 99)
        XCTAssertNil(PCMSequenceTracker.header(bytes))
        XCTAssertNil(PCMSequenceTracker.header(Array(bytes.dropLast(4)), protocolVersion: 3))
        XCTAssertNil(PCMSequenceTracker.header(bytes, protocolVersion: 4))
    }
    func testContinuityAndReplay() {
        var tracker = PCMSequenceTracker()
        XCTAssertEqual(tracker.observe(sequence: 0, elapsedMs: 20), 0)
        XCTAssertEqual(tracker.observe(sequence: 1, elapsedMs: 40), 0)
        XCTAssertEqual(tracker.observe(sequence: 4, elapsedMs: 100), 2)
        XCTAssertEqual(tracker.maxSourceIntervalMs, 60)
        XCTAssertNil(tracker.observe(sequence: 4, elapsedMs: 120))
        XCTAssertNil(tracker.observe(sequence: 5, elapsedMs: 99))
        XCTAssertNil(tracker.observe(sequence: 50_000, elapsedMs: 120))
    }
    func testHandshakeAndFailureClosure() {
        XCTAssertEqual(PhoneAudioProtocol.handshakeStatus("OK"), "OK")
        XCTAssertEqual(PhoneAudioProtocol.handshakeStatus("OK2"), "OK2")
        XCTAssertTrue(AutoCallVoiceShutdownPolicy.closeOnAudioEnd(reason: "AUDIO_SEQUENCE_INVALID", automaticAudioSession: true))
    }
}
