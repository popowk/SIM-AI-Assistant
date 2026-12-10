import Foundation

/// Debounce health transitions; no repeated alerts for a continuing fault.
public struct HealthAlertPolicy {
    private var candidate: String?
    private var candidateSince: TimeInterval = 0
    private var notified: String?
    public init() {}
    public mutating func reset() { self = Self() }
    public mutating func observe(_ issue: String?, now: TimeInterval) -> String? {
        if candidate != issue {
            candidate = issue
            candidateSince = now
            return nil
        }
        guard now - candidateSince >= (issue == nil ? 15 : 30), notified != issue else { return nil }
        let prior = notified
        notified = issue
        return issue ?? (prior != nil ? "RECOVERED" : nil)
    }
}
