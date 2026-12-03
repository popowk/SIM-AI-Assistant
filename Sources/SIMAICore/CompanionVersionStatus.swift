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

    /// A restart requires a recently observed idle phone when live monitoring
    /// is enabled. Unknown, disconnected and stale states are not idle.
    public static func permitsReplacement(
        monitoring: Bool, state: String, connected: Bool, snapshotAge: TimeInterval?
    ) -> Bool {
        if !monitoring { return state != "RINGING" && state != "OFFHOOK" }
        guard connected, state == "IDLE", let snapshotAge,
              snapshotAge >= 0, snapshotAge <= 3 else { return false }
        return true
    }
}
