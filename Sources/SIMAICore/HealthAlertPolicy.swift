import Foundation

/// Debounce health transitions; no repeated alerts for a continuing fault.
public struct HealthAlertPolicy {
    private var candidate: String?
    private var candidateSince: TimeInterval = 0
    private var notified: String?
    public init() {}
    public mutating func reset() { self = Self() }

    /// Maintenance and active calls are not observations. Discard any
    /// unfinished debounce while retaining the last reported state.
    public mutating func pause() {
        candidate = notified
        candidateSince = 0
    }

    public mutating func observe(_ issue: String?, now: TimeInterval,
                                 prepare: () -> Bool = { true }) -> String? {
        guard now.isFinite, now >= 0 else { pause(); return nil }
        if now < candidateSince { pause() }
        if candidate != issue {
            candidate = issue
            candidateSince = now
            return nil
        }
        guard now - candidateSince >= (issue == nil ? 15 : 30), notified != issue else { return nil }
        // Load credentials only for a due notification. An unavailable
        // keychain means nothing was submitted, so debounce again.
        guard prepare() else { pause(); return nil }
        let prior = notified
        notified = issue
        return issue ?? (prior != nil ? "RECOVERED" : nil)
    }
}
