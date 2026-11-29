import Foundation

/// A recording segment begins at a transport handshake, with independent
/// first-frame receipt/send timestamps for its two channels.
public struct RecordingAudioSegment {
    public var callerStart: Int
    public var assistantStart: Int
    public var callerFirst: TimeInterval?
    public var assistantFirst: TimeInterval?

    public init(callerStart: Int, assistantStart: Int,
                callerFirst: TimeInterval? = nil, assistantFirst: TimeInterval? = nil) {
        self.callerStart = callerStart
        self.assistantStart = assistantStart
        self.callerFirst = callerFirst
        self.assistantFirst = assistantFirst
    }
}

public enum RecordingSegmentTimeline {
    public struct Placement {
        public let callerRange: Range<Int>
        public let assistantRange: Range<Int>
        public let callerAt: Int
        public let assistantAt: Int
    }

    /// Place contiguous raw frame ranges onto a common estimated clock.
    /// Do not stretch, truncate or rewrite actual samples. Cap inserted
    /// silence; timestamps are Mac observation times, not hardware clocks.
    public static func placements(segments: [RecordingAudioSegment], callerFrames: Int,
                                  assistantFrames: Int, maxPaddingFrames: Int = 1_500) -> [Placement]? {
        let bound = CallAudioSessionPolicy.captureBufferSeconds * 50
        guard (0...bound).contains(callerFrames), (0...bound).contains(assistantFrames),
              !segments.isEmpty, segments.count <= 3, maxPaddingFrames >= 0, maxPaddingFrames <= 1_500,
              segments[0].callerStart == 0, segments[0].assistantStart == 0 else { return nil }
        var results: [Placement] = []
        var end = 0
        var previousFirst: TimeInterval?
        var previousBase = 0
        for i in segments.indices {
            let segment = segments[i]
            let cx = i + 1 < segments.count ? segments[i + 1].callerStart : callerFrames
            let ax = i + 1 < segments.count ? segments[i + 1].assistantStart : assistantFrames
            guard segment.callerStart >= 0, segment.assistantStart >= 0,
                  segment.callerStart <= cx, cx <= callerFrames,
                  segment.assistantStart <= ax, ax <= assistantFrames else { return nil }
            let c = cx - segment.callerStart, a = ax - segment.assistantStart
            guard c > 0 || a > 0 else { continue }
            let cf = c > 0 ? segment.callerFirst : nil
            let af = a > 0 ? segment.assistantFirst : nil
            guard (c == 0 || cf != nil), (a == 0 || af != nil),
                  [cf, af].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }),
                  let first = [cf, af].compactMap({ $0 }).min() else { return nil }
            func frames(_ seconds: Double) -> Int {
                Int(min(Double(bound + maxPaddingFrames), max(0, seconds * 50)).rounded())
            }
            var base = end
            if let previousFirst {
                guard first >= previousFirst else { return nil }
                let desired = previousBase + frames(first - previousFirst)
                base = max(end, min(end + maxPaddingFrames, desired))
            }
            let cAt = base + min(maxPaddingFrames, frames((cf ?? first) - first))
            let aAt = base + min(maxPaddingFrames, frames((af ?? first) - first))
            results.append(Placement(callerRange: segment.callerStart..<cx,
                                     assistantRange: segment.assistantStart..<ax,
                                     callerAt: cAt, assistantAt: aAt))
            end = max(cAt + c, aAt + a)
            previousFirst = first; previousBase = base
        }
        return results
    }
}
