import Foundation

/// Provider-neutral bot settings. The encoded keys are intentionally stable:
/// existing Keychain entries and the Companion's /sms/config payload use them.
public struct WebhookSettings: Codable, Equatable, Sendable {
    public let webhook: String
    public let signingSecret: String
    public let enabled: Bool

    public init(webhook: String, signingSecret: String, enabled: Bool) {
        self.webhook = webhook
        self.signingSecret = signingSecret
        self.enabled = enabled
    }

    public var provider: WebhookProvider? { WebhookProvider.detect(webhook) }

    public static func validWebhook(_ input: String) -> Bool {
        WebhookProvider.detect(input) != nil
    }
}

/// Kept for source compatibility with existing integrations.
public typealias FeishuWebhookSettings = WebhookSettings
