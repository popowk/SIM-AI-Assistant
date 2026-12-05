import Foundation

/// Store a number only when the authenticated live snapshot supplied it.
/// Never guess a number from transcript text or copy it into diagnostics.
public enum CallRecordNumber {
    /// Late metadata is eligible only for the exact connected call; a
    /// different bridge session or sequence must never update an old archive.
    public static func lateNumber(_ number: String?, session: String, sequence: Int,
                                  archiveSession: String, archiveSequence: Int) -> String? {
        guard UUID(uuidString: session) != nil, session == archiveSession,
              sequence > 0, sequence == archiveSequence else { return nil }
        return validated(number)
    }

    public static func validated(_ value: String?) -> String? {
        guard let value else { return nil }
        let number = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard number.range(of: #"^[+0-9*#() .-]{1,40}$"#, options: .regularExpression) != nil,
              number.range(of: "[0-9]", options: .regularExpression) != nil else { return nil }
        return number
    }
}
