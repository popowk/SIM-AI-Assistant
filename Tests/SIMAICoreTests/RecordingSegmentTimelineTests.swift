import XCTest
@testable import SIMAICore

final class RecordingSegmentTimelineTests: XCTestCase {
    func testReconnectPreservesRawRangesAndRealignsBothChannels() {
        let segments = [
            RecordingAudioSegment(callerStart: 0, assistantStart: 0, callerFirst: 10, assistantFirst: 10.1),
            RecordingAudioSegment(callerStart: 50, assistantStart: 45, callerFirst: 13.2, assistantFirst: 13)
        ]
        let plan = RecordingSegmentTimeline.placements(segments: segments, callerFrames: 100, assistantFrames: 95)!
        XCTAssertEqual(plan[0].callerAt, 0)
        XCTAssertEqual(plan[0].assistantAt, 5)
        XCTAssertEqual(plan[1].callerAt, 160)
        XCTAssertEqual(plan[1].assistantAt, 150)
        XCTAssertEqual(plan[1].callerRange, 50..<100)
        XCTAssertEqual(plan[1].assistantRange, 45..<95)
    }

    func testBoundedGapAndInvalidRanges() {
        let segments = [
            RecordingAudioSegment(callerStart: 0, assistantStart: 0, callerFirst: 1),
            RecordingAudioSegment(callerStart: 10, assistantStart: 0, callerFirst: 1000)
        ]
        let plan = RecordingSegmentTimeline.placements(segments: segments, callerFrames: 20, assistantFrames: 0)!
        XCTAssertEqual(plan[1].callerAt, 1510)
        XCTAssertNil(RecordingSegmentTimeline.placements(segments: segments, callerFrames: 9, assistantFrames: 0))
        XCTAssertNil(RecordingSegmentTimeline.placements(segments: [], callerFrames: 20, assistantFrames: 0))
    }
}
