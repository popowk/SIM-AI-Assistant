#if os(macOS)
import Foundation
import Security
import SIMAICore

/// Sensitive bot credentials never belong in UserDefaults, diagnostics or
/// ADB command arguments. Only the user's local login Keychain stores them.

enum WebhookStore {
    static func load() -> WebhookSettings? { AssistantCredentialStore.webhook() }

    static func save(_ value: WebhookSettings) throws {
        guard WebhookSettings.validWebhook(value.webhook),
              value.signingSecret.utf8.count <= 256 else {
            throw NSError(domain: "SIMAI.Webhook", code: 1)
        }
        try AssistantCredentialStore.saveWebhook(value)
    }
}

#endif
