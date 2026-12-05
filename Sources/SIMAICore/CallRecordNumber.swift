import Foundation

/// Store a number only when the authenticated live snapshot supplied it.
/// Never guess a number from transcript text or copy it into diagnostics.
public enum CallRecordNumber {
    public static func validated(_ value: String?) -> String? {
        guard let value else { return nil }
        let number = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard number.range(of: #"^[+0-9*#() .-]{1,40}$"#, options: .regularExpression) != nil,
              number.range(of: "[0-9]", options: .regularExpression) != nil else { return nil }
        return number
    }
}
