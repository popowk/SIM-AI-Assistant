import Foundation

/// Background checks are non-installing by default. Automatic replacement
/// always requires an explicitly selected mode and the existing fresh-idle gate.
public enum AutomaticUpdatePolicy: String, CaseIterable, Sendable {
    case off, check, install
    public static let preferenceKey = "SIMAI_AUTOMATIC_UPDATE"
    public static func selected(_ raw: String?) -> Self {
        raw.flatMap(Self.init(rawValue:)) ?? .check
    }
    public static let startupDelay: TimeInterval = 120
    public static let successInterval: TimeInterval = 24 * 60 * 60
    public static let retryInterval: TimeInterval = 60 * 60
    public static let cancellationInterval: TimeInterval = 5 * 60
    public enum Action: Equatable, Sendable {
        case none, check, install
    }

    /// Lack of a fresh phone heartbeat prevents unattended replacement,
    /// not read-only version discovery. Never silently switch an opt-in off.
    public func action(due: Bool, busy: Bool, freshIdle: Bool) -> Action {
        guard self != .off, due, !busy else { return .none }
        return self == .install && freshIdle ? .install : .check
    }

    /// Preserve the installation gate for callers asking about actual replacement.
    public func shouldRun(due: Bool, busy: Bool, freshIdle: Bool) -> Bool {
        let action = action(due: due, busy: busy, freshIdle: freshIdle)
        return self == .install ? action == .install : action == .check
    }

    public func nextCheckInterval(updateAvailable: Bool) -> TimeInterval {
        // A deferred installation should be reconsidered soon after reconnection,
        // without querying the release feed on every one-second phone tick.
        self == .install && updateAvailable ? Self.cancellationInterval : Self.successInterval
    }
}
