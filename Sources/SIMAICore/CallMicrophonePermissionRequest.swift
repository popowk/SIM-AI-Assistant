import Foundation

/// One manual microphone request, not a durable permission to forward audio.
public struct CallMicrophonePermissionRequest: Equatable, Sendable {
    public let id: UUID
    public let audioSession: String
    public let phoneSession: String
    public let sequence: Int

    public init?(audioSession: String, phoneSession: String, sequence: Int) {
        guard !audioSession.isEmpty, !phoneSession.isEmpty, sequence > 0 else { return nil }
        id = UUID()
        self.audioSession = audioSession
        self.phoneSession = phoneSession
        self.sequence = sequence
    }

    public func matches(audioSession: String, phoneSession: String, sequence: Int) -> Bool {
        self.audioSession == audioSession && self.phoneSession == phoneSession && self.sequence == sequence
    }
}
