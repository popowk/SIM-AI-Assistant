#if os(macOS)
import Foundation
import SIMAICore

/// Shared, transport-specific diagnostic collection. Never fall back to USB
/// while the user has selected an authenticated Wi-Fi connection.
enum PhoneDiagnosticsCollector {
    @MainActor
    static func collect(wifiSelected: Bool, wireless: ShizukuWiFiTransport?,
                        adbPath: String, expectedSerial: String?) async -> AndroidDiagnosticReport {
        if wifiSelected {
            guard let wireless else {
                return AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_NOT_CONNECTED")
            }
            return await wireless.collectPhoneDiagnostics()
        }
        return await Task.detached(priority: .utility) {
            ADBInspector.collectPhoneDiagnostics(at: adbPath, expectedSerial: expectedSerial)
        }.value
    }

    @MainActor
    static func clear(wifiSelected: Bool, wireless: ShizukuWiFiTransport?,
                      adbPath: String, expectedSerial: String?) async -> String {
        if wifiSelected {
            guard let wireless else { return "WIFI_NOT_CONNECTED" }
            return await wireless.clearPhoneDiagnostics()
        }
        return await Task.detached(priority: .utility) {
            ADBInspector.clearPhoneDiagnostics(at: adbPath, expectedSerial: expectedSerial)
        }.value
    }

    static func preview(_ report: AndroidDiagnosticReport) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func status(_ report: AndroidDiagnosticReport) -> String {
        "手机日志：\(report.events.count) 条 · \(report.collection["status"] ?? "UNKNOWN")"
    }
}
#endif
