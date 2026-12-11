import Foundation

/// Only confirmed package metadata participates in update decisions.
public struct CompanionVersionStatus: Equatable, Sendable {
    public let name: String
    public let code: Int

    public init?(name: String, code: Int) {
        guard name.range(of: #"^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$"#,
                         options: .regularExpression) != nil,
              (1...2_147_483_647).contains(code) else { return nil }
        self.name = name
        self.code = code
    }

    public var label: String { "v\(name) (Build \(code))" }

    public static func parseLabel(_ label: String) -> Self? {
        let parts = label.split(separator: " ")
        guard parts.count == 3, parts[0].hasPrefix("v"),
              parts[1] == "(Build", parts[2].hasSuffix(")"),
              let code = Int(parts[2].dropLast()) else { return nil }
        return Self(name: String(parts[0].dropFirst()), code: code)
    }

    public enum Action: Equatable, Sendable {
        case install, update, current, newer, unknown
    }

    public static func action(installed: Self?, absent: Bool, bundledCode: Int?) -> Action {
        guard let bundledCode, bundledCode > 0 else { return .unknown }
        if let installed {
            if installed.code < bundledCode { return .update }
            return installed.code == bundledCode ? .current : .newer
        }
        return absent ? .install : .unknown
    }
}

public enum ReceptionMaintenancePolicy {
    public static func permitsCallSensitiveOperation(
        state: String, audioActive: Bool, audioStarting: Bool, answering: Bool,
        installing: Bool, updating: Bool
    ) -> Bool {
        !audioActive && !audioStarting && !answering && !installing && !updating &&
        state != "RINGING" && state != "OFFHOOK"
    }

    /// The phone-side installation path always requires confirmed idle.
    public static func confirmedIdleRegistry(_ dump: String) -> Bool {
        let states = dump.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return !states.isEmpty && states.allSatisfy { $0 == "mCallState=0" }
    }

    public static func hasPostPreparationObservation(_ observation: Date?, preparedAt: Date) -> Bool {
        guard let observation else { return false }
        return observation >= preparedAt
    }

    public static func permitsReplacement(
        monitoring: Bool, state: String, connected: Bool, snapshotAge: TimeInterval?,
        userInitiated: Bool = false
    ) -> Bool {
        guard state != "RINGING", state != "OFFHOOK" else { return false }
        // A deliberate Mac update must be able to repair a disconnected phone
        // bridge. This does not authorize unattended replacement or APK install.
        if !monitoring || (userInitiated && !connected) { return true }
        guard connected, state == "IDLE", let snapshotAge,
              snapshotAge >= 0, snapshotAge <= 3 else { return false }
        return true
    }

    /// Recheck at the actual replacement boundary, including a fresh phone
    /// observation when connected. No phone heartbeat is required offline
    /// for a user-initiated Mac-only replacement.
    public static func permitsPreparedReplacement(
        monitoring: Bool, state: String, connected: Bool, snapshotAge: TimeInterval?,
        observation: Date?, preparedAt: Date, userInitiated: Bool
    ) -> Bool {
        guard permitsReplacement(monitoring: monitoring, state: state, connected: connected,
            snapshotAge: snapshotAge, userInitiated: userInitiated) else { return false }
        if !monitoring || (userInitiated && !connected) { return true }
        return hasPostPreparationObservation(observation, preparedAt: preparedAt)
    }
}

public struct CompanionPermissions: Codable, Equatable, Sendable {
    public let phoneState: Bool?
    public let answerCalls: Bool?
    public let receiveSMS: Bool?
    public let sendSMS: Bool?
    public let callerId: Bool?
    public let notifications: Bool?
    public let batteryExempt: Bool?
    public let shizukuAuthorized: Bool?

    public init(phoneState: Bool? = nil, answerCalls: Bool? = nil, receiveSMS: Bool? = nil,
                notifications: Bool? = nil, batteryExempt: Bool? = nil, shizukuAuthorized: Bool? = nil,
                callerId: Bool? = nil, sendSMS: Bool? = nil) {
        self.phoneState = phoneState
        self.answerCalls = answerCalls
        self.receiveSMS = receiveSMS
        self.sendSMS = sendSMS
        self.callerId = callerId
        self.notifications = notifications
        self.batteryExempt = batteryExempt
        self.shizukuAuthorized = shizukuAuthorized
    }

    private func entries(wifi: Bool) -> [(String, Bool?)] {
        [
            ("电话状态", phoneState), ("接听", answerCalls), ("收短信", receiveSMS), ("发短信", sendSMS),
            ("通知", notifications), ("来电号码", callerId), ("电池白名单", batteryExempt)
        ] + (wifi ? [("Shizuku 就绪", shizukuAuthorized)] : [])
    }

    public func hasMissingPermission(wifi: Bool) -> Bool {
        entries(wifi: wifi).contains { $0.1 == false }
    }

    public func summary(wifi: Bool) -> String {
        let permissions = entries(wifi: wifi)
        let confirmed = permissions.filter { $0.1 == true }.map { $0.0 }
        let missing = permissions.filter { $0.1 == false }.map { $0.0 }
        let unknown = permissions.filter { $0.1 == nil }.map { $0.0 }
        if confirmed.count == permissions.count { return "权限检查：全部已确认" }
        var fields: [String] = []
        if !confirmed.isEmpty { fields.append("已确认：" + confirmed.joined(separator: "、")) }
        if !missing.isEmpty { fields.append("未满足：" + missing.joined(separator: "、")) }
        if !unknown.isEmpty { fields.append("未知：" + unknown.joined(separator: "、")) }
        return fields.joined(separator: "；")
    }

    private static let adbPermissionNames = ["READ_PHONE_STATE", "ANSWER_PHONE_CALLS",
        "RECEIVE_SMS", "POST_NOTIFICATIONS", "READ_CALL_LOG", "SEND_SMS"]

    /// Fixed POSIX ERE sent to the authenticated ADB shell. Keep the
    /// extraction allowlist identical to the parser's six permissions.
    public static var adbPermissionFilter: String {
        #"^[[:space:]]*(User [0-9]+:|android\.permission\.("# +
            adbPermissionNames.joined(separator: "|") + "): granted=)"
    }

    /// Parse fixed, allowlisted dumpsys package permission lines for the
    /// current Android user. Conflicting duplicate values remain unknown.
    public static func fromADBDump(_ dump: String, user: Int, batteryExempt: Bool?) -> Self {
        var currentUser: Int?
        var values: [String: Set<Bool>] = [:]
        let names = adbPermissionNames
        for raw in dump.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let range = line.range(of: #"^User [0-9]+:"#, options: .regularExpression) {
                currentUser = Int(line[range].dropFirst(5).dropLast())
                continue
            }
            guard currentUser == user else { continue }
            for name in names {
                let prefix = "android.permission." + name + ": granted="
                if line.hasPrefix(prefix) {
                    let value = line.dropFirst(prefix.count)
                    if value.hasPrefix("true") { values[name, default: []].insert(true) }
                    else if value.hasPrefix("false") { values[name, default: []].insert(false) }
                }
            }
        }
        func value(_ key: String) -> Bool? {
            guard let observed = values[key], observed.count == 1 else { return nil }
            return observed.first
        }
        return Self(phoneState: value("READ_PHONE_STATE"), answerCalls: value("ANSWER_PHONE_CALLS"),
                    receiveSMS: value("RECEIVE_SMS"), notifications: value("POST_NOTIFICATIONS"),
                    batteryExempt: batteryExempt, callerId: value("READ_CALL_LOG"), sendSMS: value("SEND_SMS"))
    }
}


/// Shared by the production USB and Wi-Fi version readers and regression tests.
public enum CompanionInspectionPolicy {
    public enum Presence: Equatable, Sendable { case installed, absent, unknown }

    public static func presence(packageList: String, commandSucceeded: Bool) -> Presence {
        guard commandSucceeded else { return .unknown }
        let lines = packageList.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        if lines.isEmpty { return .absent }
        return lines.contains("package:com.popowk.simai.companion") ? .installed : .unknown
    }

    public struct WiFiInspection: Equatable, Sendable {
        public let version: CompanionVersionStatus
        public let permissions: CompanionPermissions
        public let lastUpdateTime: Int64?
        public let reinstallTestSupported: Bool
        public let manualInstallConfirmation: Bool
    }

    /// A bounded read-only follow-up after an ambiguous install response.
    /// Never credit another phone or an unchanged same-version reinstall.
    public struct PendingVerification: Equatable, Sendable {
        public let expectedCode: Int
        public let previousUpdateTime: Int64?
        public let trustGeneration: Int
        public let expiresAt: TimeInterval

        public init(expectedCode: Int, previousUpdateTime: Int64?, trustGeneration: Int, now: TimeInterval) {
            self.expectedCode = expectedCode
            self.previousUpdateTime = previousUpdateTime
            self.trustGeneration = trustGeneration
            self.expiresAt = now + 120
        }

        public func isActive(wifi: Bool, trustGeneration: Int, now: TimeInterval) -> Bool {
            wifi && self.trustGeneration == trustGeneration && now.isFinite && now < expiresAt
        }

        public func confirms(_ observed: WiFiInspection) -> Bool {
            CompanionInspectionPolicy.confirmsInstallation(observed, expectedCode: expectedCode,
                previousUpdateTime: previousUpdateTime)
        }
    }

    public static func confirmsInstallation(_ observed: WiFiInspection, expectedCode: Int,
                                            previousUpdateTime: Int64? = nil) -> Bool {
        guard observed.version.code == expectedCode else { return false }
        guard let previousUpdateTime else { return true }
        guard let updated = observed.lastUpdateTime else { return false }
        return updated > previousUpdateTime
    }

    public static func decodeWiFi(status: Int, data: Data) -> WiFiInspection? {
        struct Response: Decodable {
            let packageName: String
            let versionName: String
            let versionCode: Int
            let permissions: CompanionPermissions?
            let lastUpdateTime: Int64?
            let reinstallTestSupported: Bool?
            let manualInstallConfirmation: Bool?
        }
        guard status == 200, data.count <= 16_384,
              let response = try? JSONDecoder().decode(Response.self, from: data),
              response.packageName == "com.popowk.simai.companion",
              let version = CompanionVersionStatus(name: response.versionName, code: response.versionCode) else { return nil }
        return WiFiInspection(version: version, permissions: response.permissions ?? .init(),
                              lastUpdateTime: response.lastUpdateTime,
                              reinstallTestSupported: response.reinstallTestSupported == true,
                              manualInstallConfirmation: response.manualInstallConfirmation == true)
    }
}
