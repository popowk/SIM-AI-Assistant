import XCTest
import SIMAICore

final class VoiceRecoveryPolicyTests: XCTestCase {
    func testInvalidOrReversedObservationResetsEvidence() {
        var policy = VoiceRecoveryPolicy()
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: 100))
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: .infinity))
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: 200))
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: 20))
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: 25))
        XCTAssertTrue(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: 26))
    }
    func testQuietCallDoesNotRestart() {
        var policy = VoiceRecoveryPolicy()
        let start = 100.0
        for i in 0...30 {
            XCTAssertFalse(policy.observe(routeReady: true, callerRecentlyAudible: false,
                                         replyRecentlyAudible: false, now: start + Double(i)))
        }
    }
    func testPersistentMissingRouteRestartsOnce() {
        var policy = VoiceRecoveryPolicy()
        let start = 100.0
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: start))
        XCTAssertTrue(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: start + 6))
        XCTAssertFalse(policy.observe(routeReady: false, callerRecentlyAudible: false, replyRecentlyAudible: false, now: start + 30))
    }
    func testCallerAudioWithNoReplyAndReplyReset() {
        var policy = VoiceRecoveryPolicy()
        let start = 100.0
        XCTAssertFalse(policy.observe(routeReady: true, callerRecentlyAudible: true, replyRecentlyAudible: false, now: start))
        XCTAssertFalse(policy.observe(routeReady: true, callerRecentlyAudible: true, replyRecentlyAudible: true, now: start + 10))
        XCTAssertFalse(policy.observe(routeReady: true, callerRecentlyAudible: true, replyRecentlyAudible: false, now: start + 11))
        XCTAssertTrue(policy.observe(routeReady: true, callerRecentlyAudible: true, replyRecentlyAudible: false, now: start + 23))
    }
}
