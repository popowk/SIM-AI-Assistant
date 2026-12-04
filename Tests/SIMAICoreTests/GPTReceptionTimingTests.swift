import XCTest
@testable import SIMAICore

final class GPTReceptionTimingTests: XCTestCase {
    func testGPTAnswerWaitsForThreeSecondsOfReadinessOnSameRing() {
        var delay = GPTAnswerDelay()
        XCTAssertFalse(delay.canAnswer(session: "A", sequence: 5, ready: true, now: 0))
        XCTAssertFalse(delay.canAnswer(session: "A", sequence: 5, ready: true, now: 2.99))
        XCTAssertTrue(delay.canAnswer(session: "A", sequence: 5, ready: true, now: 3))
        XCTAssertFalse(delay.canAnswer(session: "A", sequence: 8, ready: true, now: 3.1))
        XCTAssertFalse(delay.canAnswer(session: "A", sequence: 8, ready: false, now: 5))
        XCTAssertFalse(delay.canAnswer(session: "A", sequence: 8, ready: true, now: 6))
        XCTAssertTrue(delay.canAnswer(session: "A", sequence: 8, ready: true, now: 9))
        XCTAssertFalse(delay.canAnswer(session: "B", sequence: 1, ready: true, now: 10))
        delay.reset()
        XCTAssertFalse(delay.canAnswer(session: "B", sequence: 1, ready: true, now: 14))
    }

    func testInitialGPTThinkingNeverCountsAsSilence() {
        var tracker = GPTCallerSilenceTracker(seconds: 1)
        for index in 0..<3_000 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: false,
                assistantSpeaking: false, now: Double(index) / 50))
        }
        XCTAssertFalse(tracker.limitReached)
        // Route has not rendered / is unavailable even if earlier reply evidence exists.
        for index in 0..<1_000 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: false, replySent: true,
                assistantSpeaking: false, now: 60 + Double(index) / 50))
        }
    }

    func testGPTQuietWindowStartsAfterReplyAndRequiresBothTimeAndFrames() {
        var tracker = GPTCallerSilenceTracker(seconds: 1)
        XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
            assistantSpeaking: true, now: 0))
        for index in 0..<750 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
                assistantSpeaking: false, now: 1 + Double(index) / 50))
        }
        XCTAssertTrue(tracker.observe(rms: 0, routeReady: true, replySent: true,
            assistantSpeaking: false, now: 16))
        XCTAssertTrue(tracker.limitReached)
        XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
            assistantSpeaking: false, now: 16.02))
        XCTAssertFalse(tracker.observe(rms: 0.02, routeReady: true, replySent: true,
            assistantSpeaking: false, now: 16.04))
        XCTAssertFalse(tracker.limitReached)

        // Buffered frames arriving in a burst cannot count as elapsed silence.
        for _ in 0..<1_000 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
                assistantSpeaking: false, now: 17))
        }
        XCTAssertFalse(tracker.limitReached)
    }

    func testInterruptedRouteAndReplyResetTheQuietWindow() {
        var tracker = GPTCallerSilenceTracker(seconds: 5)
        for index in 0..<700 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
                assistantSpeaking: false, now: Double(index) / 50))
        }
        XCTAssertFalse(tracker.observe(rms: 0, routeReady: false, replySent: true,
            assistantSpeaking: false, now: 14))
        for index in 0..<750 {
            XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
                assistantSpeaking: false, now: 15 + Double(index) / 50))
        }
        XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: true,
            assistantSpeaking: true, now: 30))
        XCTAssertFalse(tracker.limitReached)
        tracker.reset()
        XCTAssertFalse(tracker.observe(rms: 0, routeReady: true, replySent: false,
            assistantSpeaking: false, now: 100))
    }

    func testDisabledAndLocalTimingRemainUnchanged() {
        var disabled = GPTCallerSilenceTracker(seconds: 0)
        for index in 0..<1_000 {
            XCTAssertFalse(disabled.observe(rms: 0, routeReady: true, replySent: true,
                assistantSpeaking: false, now: Double(index) / 50))
        }
        var local = CallerSilenceTracker(seconds: 1)
        for _ in 0..<49 {
            XCTAssertFalse(local.observe(rms: 0, assistantSpeaking: false, switching: false))
        }
        XCTAssertTrue(local.observe(rms: 0, assistantSpeaking: false, switching: false))
    }

    func testCompactGPTTogglePreservesSharedPreference() {
        XCTAssertEqual(GPTCallerSilenceTracker.enabledSetting(true, existing: 0), 3)
        for seconds in 1...5 {
            XCTAssertEqual(GPTCallerSilenceTracker.enabledSetting(true, existing: seconds), seconds)
            XCTAssertEqual(GPTCallerSilenceTracker.enabledSetting(false, existing: seconds), 0)
        }
    }

}
