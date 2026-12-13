import Foundation

/// A single, manually confirmed SMS. No batch or automatic retry.
public struct OutgoingSMS: Codable, Sendable {
    public let id: String
    public let number: String
    public let message: String
    public let subscriptionId: Int?
    public let simSlot: Int?
    public let phoneSession: String?

    public init?(number: String, message: String, id: UUID = UUID(),
                 sim: PhoneSIMCard? = nil, phoneSession: String? = nil) {
        let normalized = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) != nil,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.utf16.count <= 500 else { return nil }
        if let sim {
            guard sim.isValid, let phoneSession, UUID(uuidString: phoneSession) != nil else { return nil }
        }
        self.subscriptionId = sim?.subscriptionId
        self.simSlot = sim?.slot
        self.phoneSession = phoneSession
        self.id = id.uuidString.lowercased()
        self.number = normalized
        self.message = message
    }
}
