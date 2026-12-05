#if os(macOS)
import Foundation
import Security
import SIMAICore

/// One login-Keychain record. Serialize read/modify/write to prevent either
/// credential from overwriting the other. Keep only a process-local cache.
enum AssistantCredentialStore {
    private struct Record: Codable {
        var schema = 1
        var webhook: WebhookSettings?
        var wifi: ShizukuWiFiCredentials?
    }

    private static let lock = NSLock()
    private static var cached: Record?
    // Do not repeatedly prompt during background polling after a denied read.
    private static var initialFailure: Error?
    private static let unified = query("com.simai.assistant.credentials", "desktop-credentials")
    private static let oldWebhook = query("com.simai.assistant.feishu-sms", "desktop-webhook-settings")
    private static let oldWiFi = query("com.simai.assistant.secure-wifi", "paired-companion")

    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func error(_ status: OSStatus) -> NSError {
        NSError(domain: "SIMAI.Keychain", code: Int(status))
    }

    private static func read<T: Decodable>(_ type: T.Type, from attributes: [String: Any]) throws -> T? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw error(status) }
        guard let data = result as? Data else { throw error(errSecDecode) }
        return try JSONDecoder().decode(type, from: data)
    }

    private static func write(_ record: Record, create: Bool) throws {
        let data = try JSONEncoder().encode(record)
        let status: OSStatus
        if create {
            var add = unified
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecValueData as String] = data
            // Never overwrite a concurrently created record during migration.
            status = SecItemAdd(add as CFDictionary, nil)
        } else {
            status = SecItemUpdate(unified as CFDictionary,
                [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw error(status) }
    }

    private static func delete(_ attributes: [String: Any]) throws {
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }

    private static func loadLocked() throws -> Record {
        if let cached { return cached }
        if let initialFailure { throw initialFailure }
        do {
            if let existing = try read(Record.self, from: unified) {
                guard existing.schema == 1 else { throw error(errSecDecode) }
                cached = existing
                return existing
            }
            // A denied or corrupt legacy read is NOT an absent credential.
            // Preserve both old items if either read or the new write fails.
            let webhook = try read(WebhookSettings.self, from: oldWebhook)
            let wifi = try read(ShizukuWiFiCredentials.self, from: oldWiFi)
            if let wifi, ShizukuWiFiCredentials(code: wifi.pin + ":" + wifi.token) == nil {
                throw error(errSecDecode)
            }
            let record = Record(webhook: webhook, wifi: wifi)
            try write(record, create: true)
            cached = record
            // Only remove old data after the complete combined record is saved.
            // If cleanup fails, the unified record remains authoritative.
            if webhook != nil { try? delete(oldWebhook) }
            if wifi != nil { try? delete(oldWiFi) }
            return record
        } catch {
            initialFailure = error
            throw error
        }
    }

    static func webhook() -> WebhookSettings? {
        lock.lock(); defer { lock.unlock() }
        return (try? loadLocked())?.webhook
    }

    static func wifi() -> ShizukuWiFiCredentials? {
        lock.lock(); defer { lock.unlock() }
        return (try? loadLocked())?.wifi
    }

    static func saveWebhook(_ value: WebhookSettings) throws {
        lock.lock(); defer { lock.unlock() }
        var record = try loadLocked()
        record.webhook = value
        try write(record, create: false)
        cached = record
    }

    static func saveWiFi(_ value: ShizukuWiFiCredentials) throws {
        lock.lock(); defer { lock.unlock() }
        var record = try loadLocked()
        record.wifi = value
        try write(record, create: false)
        cached = record
    }

    static func clearWiFi() throws {
        lock.lock(); defer { lock.unlock() }
        var record = try loadLocked()
        // Also remove any residual old Wi-Fi item, so a rollback cannot
        // silently restore a revoked trust. Leave Webhook untouched.
        try delete(oldWiFi)
        record.wifi = nil
        try write(record, create: false)
        cached = record
    }
}
#endif
