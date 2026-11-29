import XCTest
@testable import SIMAICore

final class CallRecordingTimingTests: XCTestCase {
    func testConnectionEstimateUsesPhoneRelativeTime() {
        XCTAssertEqual(CallRecordingTiming.estimatedConnectionUptime(eventMilliseconds: 1_000,
            snapshotMilliseconds: 1_500, receiptUptime: 10), 9.5)
        XCTAssertNil(CallRecordingTiming.estimatedConnectionUptime(eventMilliseconds: 2_000,
            snapshotMilliseconds: 1_000, receiptUptime: 10))
        XCTAssertNil(CallRecordingTiming.estimatedConnectionUptime(eventMilliseconds: 1,
            snapshotMilliseconds: 30_000, receiptUptime: 100))
        XCTAssertNil(CallRecordingTiming.estimatedConnectionUptime(eventMilliseconds: nil,
            snapshotMilliseconds: 1_000, receiptUptime: 10))
    }
    func testChannelStartAlignment() {
        let laterAssistant = CallRecordingTiming.leadingFrames(caller: 10, assistant: 10.1)
        XCTAssertEqual(laterAssistant.caller, 0)
        XCTAssertEqual(laterAssistant.assistant, 5)
        let laterCaller = CallRecordingTiming.leadingFrames(caller: 10.2, assistant: 10)
        XCTAssertEqual(laterCaller.caller, 10)
        XCTAssertEqual(laterCaller.assistant, 0)
        XCTAssertEqual(CallRecordingTiming.leadingFrames(caller: nil, assistant: 10).assistant, 0)
        XCTAssertEqual(CallRecordingTiming.leadingFrames(caller: 0, assistant: 9999).assistant, 0)
    }
}
