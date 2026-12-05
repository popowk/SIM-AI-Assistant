import Foundation

/// A single, manually confirmed SMS. No batch or automatic retry.
public struct OutgoingSMS: Codable, Sendable {
    public let id: String
    public let number: String
    public let message: String

    public init?(number: String, message: String, id: UUID = UUID()) {
        let normalized = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) != nil,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.utf16.count <= 500 else { return nil }
        self.id = id.uuidString.lowercased()
        self.number = normalized
        self.message = message
    }
}
