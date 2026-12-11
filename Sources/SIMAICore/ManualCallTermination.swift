import Foundation

/// Identity of a single user-requested termination. State changes, including
/// RINGING to OFFHOOK, invalidate the original request rather than redirect it.
public struct ManualCallTermination: Equatable, Sendable {
    public let id: UUID
    public let state: String
    public let session: String
    public let sequence: Int

    public init?(state: String, session: String, sequence: Int) {
        guard state == "RINGING" || state == "OFFHOOK",
              !session.isEmpty, sequence > 0 else { return nil }
        self.id = UUID()
        self.state = state
        self.session = session
        self.sequence = sequence
    }

    public func matches(state: String, session: String, sequence: Int) -> Bool {
        self.state == state && self.session == session && self.sequence == sequence
    }
}
