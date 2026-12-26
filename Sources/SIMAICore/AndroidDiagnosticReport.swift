import Foundation

/// Explicitly allowlisted phone diagnostics. Unknown or free-form fields are
/// dropped, including any unrecognized vendor-specific dump output.
public struct AndroidDiagnosticEntry: Codable, Equatable, Sendable {
    public let wallMs: Int64
    public let elapsedMs: Int64
    public let uptimeMs: Int64
    public let event: String
    public let detail: String

    public static func parse(_ text: String) -> [Self] {
        let allowed: Set<String> = [
            "PROCESS_START", "PREVIOUS_EXIT", "EXIT_HISTORY_UNAVAILABLE",
            "SERVICE_CREATE", "SERVICE_START", "SERVICE_USER_DISABLED", "SERVICE_PERMISSION_MISSING",
            "FOREGROUND_STARTED", "FOREGROUND_FAILED", "MONITOR_READY", "MONITOR_INIT_FAILED",
            "SCREEN_ON", "SCREEN_OFF", "USER_PRESENT", "DEVICE_IDLE_CHANGED", "POWER_SAVE_CHANGED",
            "POWER_RECEIVER_FAILED", "SERVICE_HEARTBEAT", "CPU_LOCK_RENEWED", "CPU_LOCK_FAILED",
            "WIFI_LOCK_FAILED", "CALL_STATE", "TASK_REMOVED", "TRIM_MEMORY", "SERVICE_DESTROY",
            "ACTIVITY_CREATE", "ACTIVITY_RESUME", "ACTIVITY_PAUSE", "USER_STOP_MONITOR",
            "PHONE_BROADCAST", "BROADCAST_WAKE_REQUESTED", "BROADCAST_WAKE_DENIED",
            "BRIDGE_STARTED", "ANSWER_RESULT", "SNAPSHOT_HEARTBEAT", "SNAPSHOT_WRITE_FAILED",
            "WIFI_LISTENER_CHECK", "WIFI_TLS_ACCEPT_RETRY", "WIFI_TLS_CAPACITY", "WIFI_STATUS_REPLY_GAP",
            "WIFI_TLS_STATUS", "WIFI_TLS_SELF_TEST", "WIFI_TLS_SELF_TEST_SERVER_FAILURE", "WIFI_TLS_START_FAILURE", "WIFI_TLS_CLIENT_FAILURE",
            "WIFI_AUTH_REJECTED", "WIFI_ANSWER_RESULT", "SHIZUKU_AUDIO_PROBE", "SHIZUKU_AUDIO_BIND", "SHIZUKU_AUDIO_BIND_FAILURE", "SHIZUKU_AUDIO_UNBIND_FAILURE",
            "WIRELESS_WORKER_FAILED", "USB_BRIDGE_LISTENING", "USB_BRIDGE_RETRY",
            "MONITOR_START_REQUEST_FAILED", "INITIAL_STATE_QUERY_FAILED", "CALL_CALLBACK_REGISTERED",
            "WIFI_APK_UPDATE", "UPDATE_KEYGUARD", "WIFI_APK_UPDATE_FAILURE", "WIFI_APK_UPDATE_RESULT",
            "CALLER_ID_PERMISSION", "SEND_SMS_PERMISSION", "APK_REPLACED"
        ]
        let keys: Set<String> = ["sdk","version","reason","status","importance","exitWallMs","error",
            "interactive","locked","idle","powerSave","ignoreBatteryOpt","backgroundRestricted",
            "cpuLock","wifiLock","running","flags","startId","state","level","transport","result","active","actual",
            "enabled","shizuku","listening","audio","trust","authorized","stage","tlsReason","serviceVersion","waitedMs","bytes","exit","granted","monitor","activity"]
        return text.split(whereSeparator: \.isNewline).prefix(2000).compactMap { line in
            guard line.utf8.count < 900,
                  let entry = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)),
                  entry.wallMs > 0, entry.elapsedMs >= 0, entry.uptimeMs >= 0,
                  entry.elapsedMs >= entry.uptimeMs, allowed.contains(entry.event),
                  entry.detail.utf8.count <= 400 else { return nil }
            if entry.event == "WIFI_LISTENER_CHECK",
               !["stage=LOCAL_OK", "stage=NO_LAN", "stage=RETRY", "stage=REBIND"].contains(entry.detail) { return nil }
            if entry.event == "WIFI_STATUS_REPLY_GAP" {
                guard entry.detail.hasPrefix("waitedMs="), let gap = Int64(entry.detail.dropFirst(9)),
                      gap >= 15_000, gap <= entry.elapsedMs else { return nil }
            }
            if entry.event == "WIFI_TLS_CAPACITY", entry.detail != "stage=BUSY" { return nil }
            if entry.event == "WIFI_TLS_ACCEPT_RETRY", !entry.detail.hasPrefix("error=") || entry.detail.contains(" ") { return nil }
            for field in entry.detail.split(separator: " ") {
                let parts = field.split(separator: "=", omittingEmptySubsequences: false)
                guard parts.count == 2, keys.contains(String(parts[0])),
                      parts[1].range(of: "^[A-Za-z0-9_.-]{1,80}$", options: .regularExpression) != nil else { return nil }
                let k = String(parts[0]), v = String(parts[1])
                if ["interactive","locked","idle","powerSave","ignoreBatteryOpt","backgroundRestricted","cpuLock","wifiLock","running","active","enabled","shizuku","listening","audio","trust","authorized"].contains(k),
                   !["true","false"].contains(v) { return nil }
                if ["sdk","reason","status","importance","exitWallMs","flags","startId","level","serviceVersion","waitedMs"].contains(k),
                   Int64(v) == nil { return nil }
                if ["state","actual"].contains(k), !["IDLE","RINGING","OFFHOOK","UNKNOWN"].contains(v) { return nil }
                if k == "version", v != "unknown", v.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) == nil { return nil }
                if k == "error", v.range(of: "^[A-Za-z_]{1,80}$", options: .regularExpression) == nil { return nil }
                if k == "result" && entry.event == "SHIZUKU_AUDIO_PROBE" {
                    guard let code = Int(v), (-1...8).contains(code) else { return nil }
                } else if ["result","transport"].contains(k),
                          v.range(of: "^[A-Z_]{1,60}$", options: .regularExpression) == nil { return nil }
                if k == "granted" {
                    guard ["CALLER_ID_PERMISSION","SEND_SMS_PERMISSION"].contains(entry.event),
                          ["true","false"].contains(v) else { return nil }
                }
                if k == "monitor" {
                    guard entry.event == "APK_REPLACED",
                          ["USER_DISABLED","PERMISSION_MISSING","RESTART_REQUESTED","RESTART_DENIED"].contains(v) else { return nil }
                }
                if k == "activity" {
                    guard entry.event == "APK_REPLACED",
                          ["START_REQUESTED","NOT_AVAILABLE"].contains(v) else { return nil }
                }
                if k == "bytes" {
                    guard entry.event == "WIFI_APK_UPDATE", let size = Int(v), (1...83_886_080).contains(size) else { return nil }
                }
                if k == "exit" {
                    guard entry.event == "WIFI_APK_UPDATE", let status = Int(v), (-1...255).contains(status) else { return nil }
                }
                if k == "stage", v.range(of: "^[A-Za-z_]{1,80}$", options: .regularExpression) == nil { return nil }
                if k == "tlsReason", !["SIGNATURE","KEY","CERTIFICATE","CIPHER","PROTOCOL","TIMEOUT","CLOSED","OTHER"].contains(v) { return nil }
            }
            return entry
        }
    }
}
public struct AndroidDiagnosticReport: Codable, Sendable {
    public var collectedAt = Date()
    public var collection: [String: String]
    public var events: [AndroidDiagnosticEntry] = []
    public var power: [String: String] = [:]
    public var idle: [String: String] = [:]
    public var display: [String: String] = [:]
    public init(status: String) { collection = ["status": status] }

    public static func parseWireless(_ data: Data) -> Self {
        struct Payload: Decodable { let schema: Int; let previous: String; let current: String }
        guard data.count <= 253952,
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.schema == 1, payload.previous.utf8.count <= 65536,
              payload.current.utf8.count <= 65536 else {
            return Self(status: "WIFI_DIAGNOSTICS_INVALID_RESPONSE")
        }
        var report = Self(status: "WIFI_AUTHORIZED")
        for (key, raw) in [("previousLog", payload.previous), ("currentLog", payload.current)] {
            let entries = AndroidDiagnosticEntry.parse(raw)
            report.collection[key] = raw.isEmpty ? "EMPTY" : (entries.isEmpty ? "NO_VALID_EVENTS" : "OK")
            report.events.append(contentsOf: entries)
        }
        report.events.sort { $0.wallMs < $1.wallMs }
        report.collection["systemDumps"] = "NOT_AVAILABLE_OVER_WIFI"
        return report
    }

    public static func extractFields(_ text: String, keys: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            guard parts.count == 2, keys.contains(String(parts[0])),
                  let first = parts[1].split(whereSeparator: \.isWhitespace).first,
                  first.range(of: "^(true|false|Awake|Asleep|Dozing|Dreaming|ON|OFF|DOZE|DOZE_SUSPEND|UNKNOWN|ACTIVE|INACTIVE|IDLE|IDLE_PENDING|IDLE_MAINTENANCE|SENSING|LOCATING|QUICK_DOZE_DELAY|WAITING_FOR_NETWORK|PRE_IDLE|OVERRIDE|[0-9]{1,18}|0x[0-9a-fA-F]{1,12})$", options: .regularExpression) != nil else { continue }
            result[String(parts[0])] = String(first)
        }
        return result
    }
}
public enum AndroidWakeResult {
    /// Classify only known errors; never export raw shell stdout or stderr.
    public static func classify(exit: Int32, output: String) -> String {
        let text = output.lowercased()
        if text.contains("foregroundservicestartnotallowed") || text.contains("startforegroundservice() not allowed") ||
           text.contains("background start not allowed") || text.contains("background execution not allowed") {
            return "PHONE_MONITOR_WAKE_BACKGROUND_RESTRICTED"
        }
        if text.contains("permission denial") || text.contains("securityexception") || text.contains("not exported") ||
           text.contains("requires permission") { return "PHONE_MONITOR_WAKE_PERMISSION_DENIED" }
        if text.contains("not found") || text.contains("does not exist") { return "PHONE_MONITOR_WAKE_COMPONENT_MISSING" }
        if text.contains("device offline") { return "PHONE_MONITOR_WAKE_ADB_OFFLINE" }
        if exit == 0 && text.contains("starting service:") && !text.contains("error") && !text.contains("exception") {
            return "PHONE_MONITOR_WAKE_REQUESTED"
        }
        return "PHONE_MONITOR_WAKE_DENIED"
    }
}
