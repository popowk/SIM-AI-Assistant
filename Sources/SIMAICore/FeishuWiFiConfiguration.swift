import Foundation

// The /sms/config endpoint and its JSON keys are a shared, provider-neutral wire contract.

/// Wire format already supported by the authenticated Companion endpoint.
public struct WebhookWiFiConfiguration: Encodable {
    public let webhook: String
    public let secret: String
    public let enabled: Bool

    public init(webhook: String, secret: String, enabled: Bool) {
        self.webhook = webhook; self.secret = secret; self.enabled = enabled
    }
    public func encoded() -> Data? {
        guard webhook.utf8.count <= 512, secret.utf8.count <= 256,
              let data = try? JSONEncoder().encode(self), (2...4096).contains(data.count) else { return nil }
        return data
    }
}

public enum WebhookWiFiSyncOutcome: Equatable {
    case saved(smsPermissionGranted: Bool)
    case invalidSettings, unauthorized, trustMismatch, unsupported, busy, saveFailed, invalidResponse, connectionFailed

    private struct Acknowledgment: Decodable {
        let ok: Bool
        let configured: Bool
        let enabled: Bool
        let smsPermissionGranted: Bool
    }

    public static func parse(status: Int, body: Data, expectedEnabled: Bool) -> Self {
        switch status {
        case 200:
            guard body.count <= 4096,
                  let ack = try? JSONDecoder().decode(Acknowledgment.self, from: body),
                  ack.ok, ack.configured, ack.enabled == expectedEnabled else { return .invalidResponse }
            return .saved(smsPermissionGranted: ack.smsPermissionGranted)
        case 400, 422: return .invalidSettings
        case 403: return .unauthorized
        case 404: return .unsupported
        case 409: return .busy
        case 500, 503: return .saveFailed
        default: return .invalidResponse
        }
    }

    // Fixed diagnostic codes only; never expose the request or response body.
    public var code: String {
        switch self {
        case .saved: return "WIFI_CONFIG_CONFIRMED"
        case .invalidSettings: return "WIFI_CONFIG_INVALID_SETTINGS"
        case .unauthorized: return "WIFI_CONFIG_AUTH_REJECTED"
        case .trustMismatch: return "WIFI_CONFIG_TRUST_MISMATCH"
        case .unsupported: return "WIFI_CONFIG_OLD_APK"
        case .busy: return "WIFI_CONFIG_CALL_ACTIVE"
        case .saveFailed: return "WIFI_CONFIG_SAVE_FAILED"
        case .invalidResponse: return "WIFI_CONFIG_INVALID_RESPONSE"
        case .connectionFailed: return "WIFI_CONFIG_CONNECTION_FAILED"
        }
    }
}

/// Source-compatibility aliases for older clients and tests; encoded bytes are unchanged.
public typealias FeishuWiFiConfiguration = WebhookWiFiConfiguration
public typealias FeishuWiFiSyncOutcome = WebhookWiFiSyncOutcome
