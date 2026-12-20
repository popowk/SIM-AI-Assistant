import Foundation

/// One incident across IP changes. Only a fresh, authenticated status ends it.
public struct WirelessRecovery: Sendable {
    private var firstFailure: TimeInterval?
    private var lastReason = ""
    private var lastStage = ""
    private var authRetryAt: TimeInterval = 0

    public init() {}

    public func canProbe(at now: TimeInterval) -> Bool { now >= authRetryAt }

    public mutating func failed(at now: TimeInterval, reason: String, stage: String,
                                rejectedUntil: TimeInterval? = nil) {
        if firstFailure == nil { firstFailure = now }
        lastReason = reason
        lastStage = stage
        if let rejectedUntil { authRetryAt = rejectedUntil }
    }

    public func diagnosticFields(at now: TimeInterval) -> [String: String] {
        guard let firstFailure else { return [:] }
        return ["lastFailure": lastReason, "lastStage": lastStage,
                "sinceFirstFailureMs": String(Int(max(0, now - firstFailure) * 1000))]
    }

    public mutating func recovered(at now: TimeInterval) -> [String: String] {
        defer { self = Self() }
        return diagnosticFields(at: now)
    }
}
