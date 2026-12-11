import XCTest
@testable import SIMAICore

final class CallAudioSessionPolicyTests: XCTestCase {
    func testTenMinuteMonotonicLimit() {
        XCTAssertFalse(CallAudioSessionPolicy.reachedLimit(start: 100, now: 280))
        XCTAssertFalse(CallAudioSessionPolicy.reachedLimit(start: 100, now: 699.99))
        XCTAssertTrue(CallAudioSessionPolicy.reachedLimit(start: 100, now: 700))
        XCTAssertFalse(CallAudioSessionPolicy.reachedLimit(start: 100, now: 99))
        XCTAssertFalse(CallAudioSessionPolicy.reachedLimit(start: 100, now: .infinity))
        XCTAssertGreaterThan(CallAudioSessionPolicy.captureBufferSeconds, CallAudioSessionPolicy.maxSeconds)
    }

    func testRecognizesLegacyAndCurrentSafetyLimitOnly() {
        XCTAssertTrue(CallAudioSessionPolicy.isLimitReason("SESSION_LIMIT_180S"))
        XCTAssertTrue(CallAudioSessionPolicy.isLimitReason(CallAudioSessionPolicy.limitReason))
        XCTAssertFalse(CallAudioSessionPolicy.isLimitReason("AUDIO_REMOTE_CLOSED"))
    }
    func testAudibleWindowUsesMonotonicTimeAndFailsClosed() {
        XCTAssertFalse(CallAudioSessionPolicy.recentlyAudible(last: nil, now: 100))
        XCTAssertTrue(CallAudioSessionPolicy.recentlyAudible(last: 100, now: 100.99))
        XCTAssertFalse(CallAudioSessionPolicy.recentlyAudible(last: 100, now: 101))
        XCTAssertTrue(CallAudioSessionPolicy.recentlyAudible(last: 100, now: 99))
        XCTAssertTrue(CallAudioSessionPolicy.recentlyAudible(last: .nan, now: 100))
        XCTAssertTrue(CallAudioSessionPolicy.recentlyAudible(last: 100, now: .infinity))
    }
}
