public enum SilenceHangupPolicy {
    // Never silently shorten an old enabled timeout to five seconds.
    public static func normalized(_ seconds: Int) -> Int {
        (0...5).contains(seconds) ? seconds : 0
    }
}

/// Conservative PCM-only heuristic. Count only contiguous quiet received
/// frames, never elapsed network downtime or the assistant's own speech.
public struct CallerSilenceTracker {
    private let targetFrames: Int
    private var quietFrames = 0
    public init(seconds: Int) { targetFrames = SilenceHangupPolicy.normalized(seconds) * 50 }

    /// The quiet threshold is intentionally lower than the old 0.008 RMS
    /// threshold. Even one speech-like frame restarts the silence window.
    public mutating func observe(rms: Double, assistantSpeaking: Bool, switching: Bool) -> Bool {
        guard targetFrames > 0, !assistantSpeaking, !switching,
              rms.isFinite, rms >= 0, rms < 0.004 else {
            quietFrames = 0
            return false
        }
        guard quietFrames < targetFrames else { return false }
        quietFrames += 1
        return quietFrames == targetFrames
    }
}
