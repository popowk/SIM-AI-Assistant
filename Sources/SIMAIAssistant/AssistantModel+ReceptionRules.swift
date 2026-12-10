#if os(macOS)
import Foundation
import SIMAICore

@MainActor
extension AssistantModel {
    func saveReceptionRules(_ rules: ReceptionRules) -> Bool {
        guard !callInProgress, !appUpdating, rules.isValid,
              let data = try? JSONEncoder().encode(rules) else { return false }
        UserDefaults.standard.set(data, forKey: "SIMAI_RECEPTION_RULES")
        receptionRules = rules
        return true
    }

    func automaticReceptionAllowed() -> Bool {
        let decision = receptionRules.decision(number: currentCallerNumber, at: Date())
        switch decision {
        case .allow: return true
        case .blacklisted: autoCallStatus = "黑名单 · 不自动接听"
        case .notWhitelisted: autoCallStatus = "非白名单 · 不自动接听"
        case .numberUnavailable: autoCallStatus = "等待来电号码 · 不自动接听"
        case .outsideSchedule: autoCallStatus = "非接待时间"
        }
        return false
    }
}
#endif
