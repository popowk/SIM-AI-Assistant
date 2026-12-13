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

    func saveSIMReception(_ slot: Int, enabled: Bool? = nil, rules: ReceptionRules? = nil) -> Bool {
        guard !callInProgress, !appUpdating, (0..<2).contains(slot) else { return false }
        var settings = simReceptionSettings
        guard settings.update(slot: slot, enabled: enabled, rules: rules),
              let data = try? JSONEncoder().encode(settings) else { return false }
        UserDefaults.standard.set(data, forKey: "SIMAI_SIM_RECEPTION_V1")
        simReceptionSettings = settings
        return true
    }

    func saveSIMSpeech(slot: Int, draft: [String: String]?) -> Bool {
        guard canSaveLocalSpeech else { return false }
        var settings = simReceptionSettings
        guard settings.saveSpeech(slot: slot, draft: draft),
              let data = try? JSONEncoder().encode(settings) else { return false }
        UserDefaults.standard.set(data, forKey: "SIMAI_SIM_RECEPTION_V1")
        simReceptionSettings = settings
        if localReceptionEnabled || localFallbackEnabled || gptCaptureEnabled { prepareLocalReception() }
        return true
    }

    func automaticReceptionAllowed() -> Bool {
        if (simRoutingSupported || simReceptionSettings.hasCustomSettings) && confirmedSIMSlot == nil {
            autoCallStatus = "等待确认来电 SIM · 不自动接听"
            return false
        }
        if let slot = confirmedSIMSlot, !simReceptionSettings.enabled(slot: slot) {
            autoCallStatus = "SIM \(slot + 1) 已关闭自动接待"
            return false
        }
        let now = Date()
        let decision = simReceptionSettings.decision(global: receptionRules, slot: confirmedSIMSlot, number: currentCallerNumber, at: now)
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
