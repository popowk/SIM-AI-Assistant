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
}
