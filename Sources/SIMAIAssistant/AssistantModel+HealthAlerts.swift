#if os(macOS)
import Foundation
import AppKit
import SIMAICore

@MainActor
extension AssistantModel {
    var menuPhoneSymbol: String {
        let symbol: String
        switch livePhoneState {
        case "RINGING": symbol = "phone.arrow.down.left.fill"
        case "OFFHOOK": symbol = "phone.fill"
        case "IDLE": symbol = phoneAudioTransportReady ? "phone.connection" : "phone"
        default: symbol = "phone"
        }
        // MenuBarExtra has no visible label when the system symbol is unavailable.
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil
            ? "phone.fill" : symbol
    }
    var menuPhoneStatus: String {
        switch livePhoneState {
        case "RINGING": return "来电"
        case "OFFHOOK": return "通话中"
        case "IDLE": return phoneAudioTransportReady ? (autoCallEnabled ? "待机 · 自动接听" : "待机 · 人工接听") : "音频待就绪"
        default: return "手机未连接"
        }
    }
    func setHealthAlertsEnabled(_ enabled: Bool) {
        guard !callInProgress, !appUpdating else { return }
        healthAlertsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_HEALTH_ALERTS")
        healthAlertPolicy.reset()
    }
    func checkHealthAlerts() {
        guard healthAlertsEnabled, autoCallEnabled, liveSyncEnabled, webhookSavedOnMac else {
            healthAlertPolicy.reset()
            return
        }
        // Ignore deliberate maintenance, pairing, and polling suspended by
        // active PCM. Do not infer a fault from transient startup.
        guard !callInProgress, !appUpdating, !adbInstalling, !wifiTrustImporting,
              !webhookSyncBusy, !webhookDrainBusy, !healthAlertBusy else {
            healthAlertPolicy.pause()
            return
        }
        let issue: String?
        if connectionTransport == "DISCONNECTED" || livePhoneState == "未连接" ||
           (useShizukuWiFi && consecutivePollFailures > 0) {
            issue = "PHONE_DISCONNECTED"
        } else if useShizukuWiFi && !isShizukuReady {
            issue = "SHIZUKU_UNAVAILABLE"
        } else if !phoneAudioTransportReady {
            issue = "AUDIO_UNAVAILABLE"
        } else if localReceptionEnabled && !localReceptionReady {
            issue = "LOCAL_ENGINE_UNAVAILABLE"
        } else { issue = nil }
        var settings: WebhookSettings?
        let event = healthAlertPolicy.observe(issue, now: ProcessInfo.processInfo.systemUptime) {
            settings = WebhookStore.load()
            return settings?.provider != nil
        }
        guard let event, let saved = settings else { return }
        let message: String
        switch event {
        case "PHONE_DISCONNECTED":
            let fields = wirelessRecovery.diagnosticFields(at: ProcessInfo.processInfo.systemUptime)
            if useShizukuWiFi, let ms = fields["sinceFirstFailureMs"].flatMap(Int.init) {
                message = "手机无线状态同步已连续失败 \(ms / 1000) 秒，自动接待可能不可用"
            } else {
                message = "手机连接异常，自动接待可能不可用"
            }
        case "SHIZUKU_UNAVAILABLE": message = "Shizuku 授权或服务未就绪"
        case "AUDIO_UNAVAILABLE": message = "电话音频通道未就绪"
        case "LOCAL_ENGINE_UNAVAILABLE": message = "本地语音引擎未就绪"
        case "RECOVERED": message = "接待连接及已检测的运行状态恢复"
        default: return
        }
        healthAlertBusy = true
        Task { [weak self] in
            let result = await LocalCallCapture.sendWebhookOnce("SIM AI Assistant · " + message, settings: saved)
            guard let self else { return }
            self.healthAlertBusy = false
            switch result {
            case .confirmed: self.healthAlertStatus = "异常通知已发送"
            case .retryable: self.healthAlertStatus = "异常通知发送失败"
            case .uncertain: self.healthAlertStatus = "异常通知送达未确认"
            }
            // No automatic resend; an uncertain delivery must not repeat.
        }
    }
}
#endif
