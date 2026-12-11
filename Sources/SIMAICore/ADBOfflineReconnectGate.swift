import Foundation

/// Serialize potentially slow ADB reconnect commands across scan sources.
public struct ADBOfflineReconnectGate {
    private var active: UUID?
    private var nextAttempt: TimeInterval = 0

    public init() {}

    public mutating func begin(now: TimeInterval) -> UUID? {
        guard active == nil, now >= nextAttempt else { return nil }
        let token = UUID()
        active = token
        return token
    }

    public mutating func finish(_ token: UUID, now: TimeInterval) {
        guard active == token else { return }
        active = nil
        nextAttempt = now + 5
    }
}
