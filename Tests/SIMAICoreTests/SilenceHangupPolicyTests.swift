import XCTest
@testable import SIMAICore

final class SilenceHangupPolicyTests: XCTestCase {
    func testSupportedDurations() {
        for value in 0...5 { XCTAssertEqual(SilenceHangupPolicy.normalized(value), value) }
    }
    func testLegacyAndInvalidDurationsDisableHangup() {
        for value in [-1, 6, 10, 60, Int.max] {
            XCTAssertEqual(SilenceHangupPolicy.normalized(value), 0)
        }
    }
}

extension SilenceHangupPolicyTests {
    func testShortQuietSpeechRestartsWindow() {
        var tracker = CallerSilenceTracker(seconds: 1)
        for _ in 0..<49 { XCTAssertFalse(tracker.observe(rms: 0.001, assistantSpeaking: false, switching: false)) }
        XCTAssertFalse(tracker.observe(rms: 0.005, assistantSpeaking: false, switching: false))
        for _ in 0..<49 { XCTAssertFalse(tracker.observe(rms: 0.001, assistantSpeaking: false, switching: false)) }
        XCTAssertTrue(tracker.observe(rms: 0.001, assistantSpeaking: false, switching: false))
        XCTAssertFalse(tracker.observe(rms: 0.001, assistantSpeaking: false, switching: false))
    }
    func testAssistantAndSwitchResetSilence() {
        for switching in [true, false] {
            var tracker = CallerSilenceTracker(seconds: 1)
            for _ in 0..<49 { XCTAssertFalse(tracker.observe(rms: 0, assistantSpeaking: false, switching: false)) }
            XCTAssertFalse(tracker.observe(rms: 0, assistantSpeaking: !switching, switching: switching))
            for _ in 0..<49 { XCTAssertFalse(tracker.observe(rms: 0, assistantSpeaking: false, switching: false)) }
            XCTAssertTrue(tracker.observe(rms: 0, assistantSpeaking: false, switching: false))
        }
    }
    func testDisabledAndInvalidSamplesNeverTrigger() {
        var disabled = CallerSilenceTracker(seconds: 0)
        for _ in 0..<500 { XCTAssertFalse(disabled.observe(rms: 0, assistantSpeaking: false, switching: false)) }
        var tracker = CallerSilenceTracker(seconds: 1)
        for _ in 0..<100 { XCTAssertFalse(tracker.observe(rms: .nan, assistantSpeaking: false, switching: false)) }
    }
}
