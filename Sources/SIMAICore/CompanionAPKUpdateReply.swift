import Foundation

/// Android's bridge can return either an error envelope or an installer result.
/// Only fixed error codes are surfaced; never render arbitrary response text.
public struct CompanionAPKUpdateReply: Decodable {
    public let error: String?
    public let result: String?

    public static func code(from data: Data) -> String {
        guard let reply = try? JSONDecoder().decode(Self.self, from: data) else { return "" }
        return reply.error ?? reply.result ?? ""
    }

    public static func isDefiniteRejection(_ code: String) -> Bool {
        ["CALL_ACTIVE", "CALL_OR_TRUST_CHANGED", "INSTALL_BUSY", "SHIZUKU_NOT_READY",
         "NOT_INSTALLED", "SIGNATURE_MISMATCH", "VERSION_DOWNGRADE", "APK_HASH_MISMATCH",
         "PACKAGE_MISMATCH", "VERSION_METADATA_MISMATCH", "INVALID_APK", "APK_METADATA_INVALID",
         "INSTALL_BLOCKED", "TEST_VERSION_MISMATCH", "SECURE_KEYGUARD", "SCREEN_PREPARATION_FAILED", "STORAGE_FULL", "STAGE_OR_HASH_FAILED", "INVALID_SIZE",
         "INVALID_CONTENT_TYPE", "INVALID_SHA256", "INVALID_VERSION", "forbidden"].contains(code)
    }
}
