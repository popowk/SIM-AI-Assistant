import Foundation

public enum CallWebhookRetryPolicy {
    public static func mayAttempt(state: String?, attempts: Int) -> Bool {
        (state == nil || state == "pending") && (0..<48).contains(attempts)
    }
    public static func delay(after attempts: Int) -> TimeInterval {
        min(1800, 60 * pow(2, Double(min(max(attempts, 1) - 1, 5))))
    }
}
