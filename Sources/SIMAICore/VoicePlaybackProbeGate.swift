import Foundation

/// Rate-limit read-only WebKit checks, including ones whose callbacks stall.
/// Uses monotonic time supplied by the caller so wall-clock adjustments cannot
/// freeze the next request. A late completion cannot clear a newer probe.
public struct VoicePlaybackProbeGate {
    private var lastStarted: TimeInterval?
    private var pending: UUID?

    public init() {}

    public mutating func begin(now: TimeInterval) -> UUID? {
        if let lastStarted {
            let age = now - lastStarted
            guard age >= 3 else { return nil }
            if pending != nil && age < 8 { return nil }
        }
        let id = UUID()
        lastStarted = now
        pending = id
        return id
    }

    public mutating func complete(_ id: UUID) -> Bool {
        guard pending == id else { return false }
        pending = nil
        return true
    }

    public mutating func reset() {
        lastStarted = nil
        pending = nil
    }
}
