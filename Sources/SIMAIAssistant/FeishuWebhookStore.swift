#if os(macOS)
import Foundation
import Security
import SIMAICore

/// Sensitive bot credentials never belong in UserDefaults, diagnostics or
/// ADB command arguments. Only the user's local login Keychain stores them.
struct WebhookSettings: Codable {
    let webhook: String
    let signingSecret: String
    let enabled: Bool

    var provider: WebhookProvider? { WebhookProvider.detect(webhook) }

    static func validWebhook(_ input: String) -> Bool {
        WebhookProvider.detect(input) != nil
    }
}

enum WebhookStore {
    // Retain the original Keychain service so existing credentials are read in place.
    private static let service = "com.simai.assistant.feishu-sms"
    private static let account = "desktop-webhook-settings"

    private static var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> WebhookSettings? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(WebhookSettings.self, from: data)
    }

    static func save(_ value: WebhookSettings) throws {
        guard WebhookSettings.validWebhook(value.webhook),
              value.signingSecret.utf8.count <= 256 else {
            throw NSError(domain: "SIMAI.Webhook", code: 1)
        }
        let data = try JSONEncoder().encode(value)
        var add = attributes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updated = SecItemUpdate(attributes as CFDictionary,
                                        [kSecValueData as String: data] as CFDictionary)
            guard updated == errSecSuccess else {
                throw NSError(domain: "SIMAI.Keychain", code: Int(updated))
            }
        } else if status != errSecSuccess {
            throw NSError(domain: "SIMAI.Keychain", code: Int(status))
        }
    }
}
#endif


// Legacy source aliases; persisted Keychain service/account and Codable keys remain unchanged.
typealias FeishuWebhookSettings = WebhookSettings
typealias FeishuWebhookStore = WebhookStore
