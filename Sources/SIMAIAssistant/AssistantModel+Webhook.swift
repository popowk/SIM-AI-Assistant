#if os(macOS)
import Foundation
import SIMAICore

/// Webhook settings, authenticated transport sync, and transcript queue lifecycle.
/// Kept separate from the call/audio state machine so those protocols remain isolated.
@MainActor
extension AssistantModel {
    func drainCallWebhookIfNeeded() {
        guard localSendTranscript, !webhookDrainBusy, !appUpdating, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK",
              ProcessInfo.processInfo.systemUptime >= nextCallWebhookDrainAt else { return }
        nextCallWebhookDrainAt = ProcessInfo.processInfo.systemUptime + 60
        guard let settings = WebhookStore.load() else { return }
        webhookDrainBusy = true
        Task { [weak self] in
            let result = await CallWebhookOutbox.shared.drain(settings: settings)
            guard let self else { return }
            self.webhookDrainBusy = false
            if result.uncertain > 0 || result.confirmed > 0 {
                self.log(result.uncertain > 0 ? .warn : .info, .system, "Webhook 通话文字队列处理完成",
                    details: ["confirmed": String(result.confirmed),
                              "uncertain": String(result.uncertain),
                              "retryScheduled": String(result.retried)])
            }
        }
    }

    private var canChangeWebhookSettings: Bool {
        !webhookSyncBusy && !appUpdating && !adbInstalling && !webhookDrainBusy &&
        !liveVoiceActive && !liveVoiceStarting && !answerCallBusy &&
        pendingCaptureFinalizations == 0 &&
        livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
    }

    func testSavedWebhook() {
        guard canChangeWebhookSettings, let saved = WebhookStore.load(),
              let provider = saved.provider else { return }
        webhookSyncBusy = true
        webhookSyncStatus = "正在测试\(provider.label)机器人……"
        Task { [weak self] in
            let result = await LocalCallCapture.sendWebhookOnce(
                "SIM AI Assistant · Webhook 测试通知（不包含个人信息）", settings: saved)
            guard let self else { return }
            self.webhookSyncBusy = false
            switch result {
            case .confirmed:
                self.webhookSyncStatus = "\(provider.label)测试发送成功"
            case .retryable:
                self.webhookSyncStatus = "\(provider.label)测试失败，请检查网络及机器人配置"
            case .uncertain:
                self.webhookSyncStatus = "测试送达未确认，请查看机器人群；未自动重试"
            }
        }
    }

    func saveWebhookSettings() {
        guard canChangeWebhookSettings else {
            webhookSyncStatus = "接待、更新或消息处理中，请空闲后保存"
            return
        }
        let value = WebhookSettings(
            webhook: webhookDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            signingSecret: WebhookProvider.detect(webhookDraft) == .wecom ? "" : webhookSigningSecretDraft,
            enabled: webhookForwardEnabled)
        guard WebhookSettings.validWebhook(value.webhook),
              value.signingSecret.utf8.count <= 256 else {
            webhookSyncStatus = "地址格式无效：仅接受飞书或企业微信官方机器人 HTTPS Webhook"
            return
        }
        do {
            let previous = WebhookStore.load()
            try WebhookStore.save(value)
            if previous?.webhook != value.webhook || previous?.signingSecret != value.signingSecret {
                setPreauthorizedCallCapture(false)
            }
            webhookSavedOnMac = true
            webhookDraft = value.webhook
            webhookSigningSecretDraft = value.signingSecret
            webhookSyncStatus = "已安全保存到 Mac 钥匙串；正在尝试同步手机"
            log(.info, .system, "用户已在 Mac 钥匙串保存 Webhook 短信设置（不记录凭证）")
            syncWebhookSettings()
        } catch {
            webhookSyncStatus = "Mac 钥匙串保存失败，请检查钥匙串访问权限"
            log(.warn, .system, "Mac 钥匙串无法保存Webhook 设置（仅错误类别）")
        }
    }

    func syncWebhookSettings() {
        guard !webhookSyncBusy, !adbInstalling, !appUpdating,
              !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else {
            webhookSyncStatus = "正在接待或安装更新，请空闲后重试同步"
            return
        }
        guard let saved = WebhookStore.load() else {
            webhookSyncStatus = "Mac 尚无已保存的 Webhook，请先保存"
            return
        }
        pendingWebhookRestore = nil
        if useShizukuWiFi {
            guard wifiDirectActive, let transport = shizukuTransport,
                  livePhoneState == "IDLE" else {
                webhookSyncStatus = "Mac 已保存；请连接已信任手机的 Shizuku Wi-Fi，空闲后同步"
                return
            }
            let generation = wifiTrustGeneration
            webhookSyncBusy = true
            webhookSyncStatus = "正在通过加密 Shizuku Wi-Fi 同步设置……"
            Task { [weak self] in
                let outcome = await transport.syncWebhookSettings(saved)
                guard let self else { return }
                self.webhookSyncBusy = false
                guard self.useShizukuWiFi, self.wifiTrustGeneration == generation else {
                    self.webhookSyncStatus = "连接信任已变化，请确认目标手机后重新同步"
                    return
                }
                switch outcome {
                case .saved(let smsPermissionGranted):
                    self.webhookSyncStatus = saved.enabled && !smsPermissionGranted
                        ? "已通过 Wi-Fi 同步；请在手机授予短信权限"
                        : "已通过 Wi-Fi 同步手机配置" + (saved.enabled ? "（短信转发已开启）" : "（短信转发已关闭）")
                    self.log(.info, .system, "Webhook 设置已通过已信任的 Wi-Fi 手机同步",
                             details: ["syncStage": "WIFI_CONFIG_CONFIRMED",
                                       "smsPermissionGranted": String(smsPermissionGranted)])
                default:
                    let guidance: String
                    switch outcome {
                    case .trustMismatch, .unauthorized: guidance = "手机信任或授权失效，请检查连接后重试"
                    case .unsupported: guidance = "手机版本不支持无线配置，请使用 USB ADB 同步或更新 Companion"
                    case .invalidSettings: guidance = "配置格式无效，请检查地址；企业微信需要新版 Companion"
                    case .busy: guidance = "手机正在处理通话，请空闲后重试"
                    case .saveFailed: guidance = "手机未能确认保存，请检查手机存储或重试"
                    case .invalidResponse: guidance = "手机未返回一致的配置确认，请重试"
                    default: guidance = "无线连接失败，请检查 Shizuku Wi-Fi 后重试"
                    }
                    self.webhookSyncStatus = "Mac 已保存；手机未确认同步：" + guidance
                    self.log(.warn, .system, "Webhook 无线同步未确认", details: ["reason": outcome.code])
                }
            }
            return
        }
        webhookSyncBusy = true
        webhookSyncStatus = "正在检查唯一已授权手机，并通过 ADB 安全下发配置……"
        let path = selectedADBPath
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                ADBInspector.syncWebhookSettings(at: path, settings: saved)
            }.value
            guard let self else { return }
            self.webhookSyncBusy = false
            if result.succeeded {
                self.webhookSyncStatus = "配置已写入手机私有目录；打开 Companion 或收到下一条短信时自动导入。短信权限仍需手机授权。"
                self.log(.info, .system, "Webhook 设置已安全下发到唯一已授权手机",
                         details: ["syncStage": result.code])
            } else {
                let guidance: String
                switch result.code {
                case "ADB_MISSING":
                    guidance = "Mac 未发现 ADB，请在上方选择 adb 可执行文件"
                case "ADB_UNAUTHORIZED":
                    guidance = "手机 USB 调试尚未授权，请解锁手机并允许此 Mac"
                case "ADB_NO_AUTHORIZED_PHONE":
                    guidance = "未找到已授权手机，请检查 USB 或无线 ADB"
                case "ADB_MULTIPLE_AUTHORIZED_PHONES":
                    guidance = "连接了多台已授权手机；为防止配置发错设备，请只保留一台"
                case "ANDROID_COMPANION_UPDATE_REQUIRED":
                    guidance = "手机 Companion 版本太旧，请安装内置新版 APK 后重新同步"
                case "ANDROID_COMPANION_NOT_FOUND":
                    guidance = "手机上未发现 Companion，请先安装新版 Android APK"
                case "ANDROID_COMPANION_VERSION_UNKNOWN":
                    guidance = "无法确认手机 Companion 版本，请重新连接后检测"
                case "ADB_CONFIG_RUN_AS_FAILED":
                    guidance = "手机拒绝应用私有目录写入；确认新版 Companion 为调试包、ADB Shell 可用"
                case "ADB_DEVICES_TIMEOUT", "ANDROID_PACKAGE_QUERY_TIMEOUT",
                     "ADB_CONFIG_WRITE_TIMEOUT":
                    guidance = "ADB 响应超时；手机解锁后重试并检查锁屏省电限制"
                case "ADB_CONFIG_STDIN_FAILED", "ADB_CONFIG_PROCESS_LAUNCH":
                    guidance = "ADB 安全写入进程失败；检查 Mac 的 ADB 和文件权限"
                default:
                    guidance = "同步失败，请导出脱敏诊断包查看错误类别"
                }
                self.webhookSyncStatus = "Mac 已保存；手机未同步：\(guidance)"
                self.log(.warn, .system, "Webhook 设置未能下发手机",
                         details: ["reason": result.code])
            }
        }
    }

    func restoreWebhookAfterAPKInstall() {
        guard WebhookStore.load() != nil else { return }
        if !useShizukuWiFi {
            syncWebhookSettings()
        } else if wifiCredentials != nil {
            pendingWebhookRestore = (wifiTrustGeneration, ProcessInfo.processInfo.systemUptime + 120)
            webhookSyncStatus = "等待已信任手机恢复 Wi-Fi，随后同步 Webhook 配置"
        } else {
            webhookSyncStatus = "Mac 已保存；请先重新建立手机信任，再手动同步 Webhook 配置"
        }
    }

    func expirePendingWebhookRestore() {
        guard let pending = pendingWebhookRestore else { return }
        if !useShizukuWiFi || pending.trustGeneration != wifiTrustGeneration || ProcessInfo.processInfo.systemUptime >= pending.expires {
            pendingWebhookRestore = nil
            webhookSyncStatus = "未自动恢复 Webhook 配置；请确认手机连接后手动同步"
        }
    }

    func tryPendingWebhookRestore() {
        expirePendingWebhookRestore()
        guard pendingWebhookRestore != nil else { return }
        guard wifiDirectActive, livePhoneState == "IDLE", !adbInstalling,
              !appUpdating, !webhookSyncBusy, !answerCallBusy,
              !liveVoiceActive, !liveVoiceStarting else { return }
        pendingWebhookRestore = nil
        syncWebhookSettings()
    }

}
#endif
