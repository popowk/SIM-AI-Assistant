import Foundation

/// Bounded reception sessions. The Android helper and TLS relay use a small
/// additional safety margin so Mac can perform the guarded hang-up first.
public enum CallAudioSessionPolicy {
    public static let maxSeconds = 600
    public static let captureBufferSeconds = maxSeconds + 10
    public static let limitReason = "SESSION_LIMIT_600S"

    public static func reachedLimit(start: TimeInterval, now: TimeInterval) -> Bool {
        guard start.isFinite, now.isFinite, now >= start else { return false }
        return now - start >= Double(maxSeconds)
    }

    /// Compare monotonic observation times, never wall-clock dates. Invalid
    /// or reversed observations conservatively suppress automatic hang-up.
    public static func recentlyAudible(last: TimeInterval?, now: TimeInterval) -> Bool {
        guard now.isFinite, now >= 0 else { return true }
        guard let last else { return false }
        guard last.isFinite, last >= 0, now >= last else { return true }
        return now - last < 1
    }

    public static func isLimitReason(_ reason: String) -> Bool {
        reason == limitReason || reason == "SESSION_LIMIT_180S"
    }
}
