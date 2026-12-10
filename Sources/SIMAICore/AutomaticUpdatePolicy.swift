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
    public func shouldRun(due: Bool, busy: Bool, freshIdle: Bool) -> Bool {
        guard self != .off, due, !busy else { return false }
        return self == .check || freshIdle
    }
}
