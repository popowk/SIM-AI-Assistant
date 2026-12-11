import Foundation

/// A single bounded recovery per call; do not restart just because both parties
/// are quiet. A missing verified route is different from audible caller PCM
/// with no recent GPT return. The periodic health tick supplies monotonic uptime.
public struct VoiceRecoveryPolicy {
    public private(set) var hasAttempted = false
    private var routeMissingSince: TimeInterval?
    private var callerUnansweredSince: TimeInterval?
    private var lastObservation: TimeInterval?
    public init() {}
    public mutating func resetObservation() {
        routeMissingSince = nil
        callerUnansweredSince = nil
        lastObservation = nil
    }
    public mutating func observe(routeReady: Bool, callerRecentlyAudible: Bool,
                                 replyRecentlyAudible: Bool, now: TimeInterval) -> Bool {
        guard !hasAttempted else { return false }
        guard now.isFinite, now >= 0 else { resetObservation(); return false }
        if let lastObservation, now < lastObservation { resetObservation() }
        lastObservation = now
        if routeReady { routeMissingSince = nil }
        else if routeMissingSince == nil { routeMissingSince = now }
        if callerRecentlyAudible && !replyRecentlyAudible {
            if callerUnansweredSince == nil { callerUnansweredSince = now }
        } else { callerUnansweredSince = nil }
        let missing = routeMissingSince.map { (now - $0) >= 6 } ?? false
        let unanswered = callerUnansweredSince.map { (now - $0) >= 12 } ?? false
        guard missing || unanswered else { return false }
        hasAttempted = true
        return true
    }
}
