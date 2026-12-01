#if os(macOS)
import Foundation
import AppKit
import AVFoundation
import OSLog
import SwiftUI
import SIMAICore

@MainActor
final class AssistantModel: ObservableObject {
    @Published var audio = AudioSnapshot()
    @Published var events: [DiagnosticEvent] = []
    @Published var probeStatus = "尚未测试"
    @Published var adbStatus = "未检测 ADB"
    @Published var adbChecking = false
    @Published var autoADBDetectionEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_AUTO_ADB") as? Bool ?? true
    @Published var adbDiscoveryDescription = "自动识别中"
    @Published var lastADBScanAt: Date?
    @Published var adbInstalling = false
    @Published private(set) var appUpdating = false

    private var webhookDrainBusy = false
    private var nextUpdateBackupMaintenance = Date.distantPast
    private var updateBackupMaintenanceBusy = false

    private var canInstallAppUpdate: Bool {
        !adbInstalling && !answerCallBusy && !liveVoiceActive && !liveVoiceStarting &&
        !localModelDownloading && !phoneDiagnosticsCollecting && !feishuSyncBusy &&
        pendingCaptureFinalizations == 0 && !recordingRecoveryBusy &&
        !webhookDrainBusy && !updateBackupMaintenanceBusy &&
        livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
    }

    func updateApplication() {
        guard !appUpdating, canInstallAppUpdate else { return }
        appUpdating = true
        Task { [weak self] in
            do {
                let prepared = try await IncrementalAppUpdater.prepare()
                guard let self else {
                    if let prepared { prepared.discard() }
                    return
                }
                guard let prepared else {
                    self.appUpdating = false
                    self.alertText = "已是最新版本"
                    return
                }
                guard self.canInstallAppUpdate else {
                    prepared.discard()
                    self.appUpdating = false
                    self.alertText = "当前正在接待或处理通话，请空闲后重新更新"
                    return
                }
                let helper = try prepared.scheduleReplacement()
                self.log(.info, .system, "已校验增量更新，正在重新启动",
                    details: ["downloadedFiles": String(prepared.downloadedFiles),
                              "downloadedBytes": String(prepared.downloadedBytes)])
                // Keep the Process alive through shutdown. The installer waits
                // for this PID to exit before replacing the app bundle.
                withExtendedLifetime(helper) {
                    self.shutdownForAppExit()
                    NSApp.terminate(nil)
                }
            } catch {
                guard let self else { return }
                self.appUpdating = false
                self.alertText = "更新未安装：" + ((error as? AppUpdateFailure)?.message ?? "下载或校验失败，请稍后重试")
            }
        }
    }
    @Published var apkInstallStatus = "尚未安装伴侣 APK"
    @Published var liveSyncEnabled = UserDefaults.standard.object(forKey: "SIMAI_LIVE_SYNC") as? Bool ?? true
    @Published var liveBridgeStatus = "正在检查手机连接"
    @Published var livePhoneState = "未连接"
    @Published var connectionTransport = "DISCONNECTED" // "WIFI_DIRECT", "ADB_HTTP", "ADB_FILE", "DISCONNECTED"
    @Published private(set) var wifiHost = UserDefaults.standard.string(forKey: "simai_companion_wifi_host") ?? "" {
        didSet {
            UserDefaults.standard.set(wifiHost, forKey: "simai_companion_wifi_host")
            if useShizukuWiFi && oldValue != wifiHost && !liveVoiceActive && !liveVoiceStarting {
                closeLiveBridge()
                wifiDirectActive = false; shizukuAudioReady = false; isShizukuReady = false
                livePhoneState = "未连接"; connectionTransport = "DISCONNECTED"
                resetBridgeRetry()
            }
        }
    }
    @Published var wifiDirectActive = false
    @Published private(set) var useShizukuWiFi = UserDefaults.standard.bool(forKey: "SIMAI_SHIZUKU_WIFI_MODE")
    @Published private(set) var shizukuAudioReady = false
    @Published private(set) var wifiPairStatus = ShizukuWiFiCredentials.load() == nil ? "等待首次 ADB 信任" : "已信任手机，自动发现中"
    @Published private(set) var wifiTrustImporting = false
    private var nextUSBTrustAttempt = Date.distantPast
    private var nextWiFiDiscoveryAttempt = Date.distantPast
    private var wifiTrustGeneration = 0
    private var wifiCredentials = ShizukuWiFiCredentials.load()
    private var shizukuTransport: ShizukuWiFiTransport? {
        ShizukuWiFiTransport(host: wifiHost, credentials: wifiCredentials)
    }
    private var phoneAudioTransportReady: Bool {
        PhoneTransportReadiness.ready(wifi: useShizukuWiFi, adbAuthorized: adbWasAuthorized, authenticatedWiFi: wifiDirectActive, shizukuAuthorized: isShizukuReady, shizukuAudioReady: shizukuAudioReady)
    }
    func selectPhoneTransport(_ wifi: Bool) {
        guard wifi != useShizukuWiFi, !liveVoiceActive, !liveVoiceStarting, !answerCallBusy, !feishuSyncBusy,
              !adbInstalling, !wifiTrustImporting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        closeLiveBridge()
        bridgeCursor = PhoneBridgeCursor()
        livePhoneState = "未连接"
        connectionTransport = "DISCONNECTED"
        wifiDirectActive = false; shizukuAudioReady = false; isShizukuReady = false
        resetBridgeRetry()
        adbScanGeneration += 1; adbChecking = false
        useShizukuWiFi = wifi
        wifiTrustGeneration += 1
        nextUSBTrustAttempt = .distantPast
        nextWiFiDiscoveryAttempt = .distantPast
        consecutivePollFailures = 0
        UserDefaults.standard.set(wifi, forKey: "SIMAI_SHIZUKU_WIFI_MODE")
        if !wifi { autoInspectADBIfNeeded(force: true) }
        pollLiveBridge()
    }
    func reestablishWiFiTrust() {
        guard useShizukuWiFi, !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              !wifiTrustImporting, !feishuSyncBusy, !adbInstalling,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        ShizukuWiFiCredentials.clear()
        wifiCredentials = nil
        wifiTrustGeneration += 1
        closeLiveBridge(); bridgeCursor = PhoneBridgeCursor()
        wifiDirectActive = false; shizukuAudioReady = false; isShizukuReady = false
        wifiHost = ""
        livePhoneState = "未连接"; connectionTransport = "DISCONNECTED"
        nextUSBTrustAttempt = .distantPast
        nextWiFiDiscoveryAttempt = .distantPast
        consecutivePollFailures = 0
        wifiPairStatus = "请连接已授权 USB 或已配对的无线 ADB，手机启动并授权 Shizuku"
        resetBridgeRetry()
    }
    private func importWiFiTrustIfNeeded() {
        guard useShizukuWiFi, wifiCredentials == nil, !wifiTrustImporting, !adbInstalling,
              !adbChecking, !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK",
              Date() >= nextUSBTrustAttempt else { return }
        wifiTrustImporting = true
        nextUSBTrustAttempt = Date().addingTimeInterval(5)
        let path = selectedADBPath
        let generation = wifiTrustGeneration
        Task { [weak self] in
            let imported = await Task.detached(priority: .utility) {
                ADBInspector.importAuthorizedWiFiTrust(at: path)
            }.value
            guard let self else { return }
            self.wifiTrustImporting = false
            guard self.useShizukuWiFi, self.wifiCredentials == nil, generation == self.wifiTrustGeneration,
                  self.selectedADBPath == path else { return }
            guard let (credential, ip) = imported else {
                self.wifiPairStatus = "首次需连接一台已授权 USB 或无线 ADB 手机，并在手机授权 Shizuku"
                return
            }
            guard credential.save() else {
                self.wifiPairStatus = "无法保存本机钥匙串信任，请检查系统权限"
                return
            }
            self.wifiCredentials = credential
            self.closeLiveBridge(); self.bridgeCursor = PhoneBridgeCursor()
            self.consecutivePollFailures = 0
            self.wifiHost = ip ?? ""
            self.wifiPairStatus = "手机信任已自动保存，等待无线连接验证"
            self.log(.info, .call, "已通过授权 ADB 建立手机无线信任")
            self.resetBridgeRetry()
            self.autoDiscoverWiFiCompanionIfNeeded()
            self.pollLiveBridge()
        }
    }
    @Published var isShizukuReady = false
    @Published var wifiPingStatus = ""
    @Published var wifiPingTesting = false
    @Published var shizukuLaunching = false
    @Published var shizukuStatusMessage = ""
    let wifiDiscovery = BonjourWiFiScanner()
    private var consecutivePollFailures: Int = 0
    private let maxPollFailuresBeforeDisconnect: Int = 3

    @Published var answerCallBusy = false
    @Published var answerCallStatus = ""
    @Published var autoCallEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_AUTO_CALL") as? Bool ?? true
    @Published var localReceptionEnabled = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_RECEPTION")
    @Published private(set) var localFallbackEnabled = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_FALLBACK")
    private var localFallbackForCurrentRing = false
    @Published private(set) var gptCaptureEnabled = UserDefaults.standard.bool(forKey: "SIMAI_GPT_CAPTURE")
    @Published private(set) var callCaptureAwaitingApproval = false
    @Published private(set) var callCaptureApproved = false
    @Published private(set) var preauthorizedCallCapture = UserDefaults.standard.bool(forKey: "SIMAI_PREAUTHORIZED_CAPTURE_V1")
    func setPreauthorizedCallCapture(_ enabled: Bool) {
        // Only an explicit idle-time user confirmation can enable this policy.
        if enabled {
            guard !liveVoiceActive, !liveVoiceStarting, livePhoneState != "RINGING",
                  livePhoneState != "OFFHOOK", localRecordAudio || localSendTranscript else { return }
            if localSendTranscript {
                guard let saved = FeishuWebhookStore.load(),
                      FeishuWebhookSettings.validWebhook(saved.webhook) else {
                    alertText = "请先保存 Webhook，再启用预先授权的自动转发。"
                    return
                }
            }
        }
        let wasEnabled = preauthorizedCallCapture
        preauthorizedCallCapture = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_PREAUTHORIZED_CAPTURE_V1")
        if !enabled && wasEnabled && callCaptureAwaitingApproval {
            voiceStream?.revokeCallCapture()
            callCaptureApproved = false
            callCaptureAwaitingApproval = false
            localCaptureStatus = "已停止本次录音与转发"
        }
    }
    @Published private(set) var approvedLocalSpeech = UserDefaults.standard.string(forKey: "SIMAI_APPROVED_LOCAL_SPEECH_V1") ?? ""
    var localSpeechReview: String {
        LocalReceptionPolicy.Reply.allCases.map { phrase in
            let custom = (phrase == .greeting ? localGreeting : phrase == .goodbye ? localGoodbye : "").trimmingCharacters(in: .whitespacesAndNewlines)
            return custom.isEmpty ? phrase.text : String(custom.prefix(100))
        }.joined(separator: "\n")
    }
    var localSpeechApproved: Bool { !approvedLocalSpeech.isEmpty && approvedLocalSpeech == localSpeechReview }
    func approveLocalSpeech() {
        guard !liveVoiceActive, !liveVoiceStarting, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        approvedLocalSpeech = localSpeechReview
        UserDefaults.standard.set(approvedLocalSpeech, forKey: "SIMAI_APPROVED_LOCAL_SPEECH_V1")
        if localReceptionEnabled || localFallbackEnabled { prepareLocalReception() }
    }
    func revokeLocalSpeechApproval() {
        approvedLocalSpeech = ""
        UserDefaults.standard.removeObject(forKey: "SIMAI_APPROVED_LOCAL_SPEECH_V1")
    }
    func setCurrentCallCaptureApproval(_ enabled: Bool) {
        guard callCaptureAwaitingApproval, liveVoiceActive, livePhoneState == "OFFHOOK",
              voiceStream?.setCallCaptureAuthorization(enabled) == true else { return }
        callCaptureApproved = enabled
        if !enabled { callCaptureAwaitingApproval = false }
        localCaptureStatus = enabled ? "录音 / 转写中" : "已停止本次录音与推送，记录已清除"
    }
    @Published private(set) var localReceptionReady = false
    @Published private(set) var localReceptionStatus = "未准备本地接待引擎"
    @Published private(set) var localReceptionText: [String] = []
    @Published private(set) var localReceptionPreparing = false
    @Published private(set) var localModelDownloading = false
    @Published var gptReceptionPrompt = UserDefaults.standard.string(forKey: "SIMAI_GPT_RECEPTION_PROMPT") ?? "你是王先生的AI电话助理。用简短自然的中文接听，开场说：喂，你好，有什么事情吗？询问来电目的，记录需要转达的事项，不替王先生承诺，不索取密码、验证码或支付信息。对方结束通话时礼貌告别。" {
        didSet { UserDefaults.standard.set(gptReceptionPrompt, forKey: "SIMAI_GPT_RECEPTION_PROMPT") }
    }
    func copyGPTReceptionPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(gptReceptionPrompt, forType: .string)
        embeddedVoiceStatus = "已复制接待提示词，请粘贴至 ChatGPT 个性化设置或当前接待对话。"
    }
    @Published var localGreeting = UserDefaults.standard.string(forKey: "SIMAI_LOCAL_GREETING") ?? "喂，你好，有什么事情吗？" {
        didSet { UserDefaults.standard.set(localGreeting, forKey: "SIMAI_LOCAL_GREETING") }
    }
    @Published var localGoodbye = UserDefaults.standard.string(forKey: "SIMAI_LOCAL_GOODBYE") ?? "好的，我会帮你转告王先生，再见。" {
        didSet { UserDefaults.standard.set(localGoodbye, forKey: "SIMAI_LOCAL_GOODBYE") }
    }
    @Published var silenceHangupSeconds = SilenceHangupPolicy.normalized(UserDefaults.standard.object(forKey: "SIMAI_SILENCE_HANGUP") as? Int ?? 0) {
        didSet { UserDefaults.standard.set(silenceHangupSeconds, forKey: "SIMAI_SILENCE_HANGUP") }
    }
    @Published private(set) var localModelStatus = LocalModelStore.filesPresent ? "模型已缓存" : "模型未下载"
    @Published var localRecordAudio = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_RECORD_AUDIO") {
        didSet {
            UserDefaults.standard.set(localRecordAudio, forKey: "SIMAI_LOCAL_RECORD_AUDIO")
            if localRecordAudio != oldValue { setPreauthorizedCallCapture(false) }
        }
    }
    @Published var localSendTranscript = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_SEND_TRANSCRIPT") {
        didSet {
            UserDefaults.standard.set(localSendTranscript, forKey: "SIMAI_LOCAL_SEND_TRANSCRIPT")
            if localSendTranscript != oldValue { setPreauthorizedCallCapture(false) }
        }
    }
    @Published private(set) var localCaptureStatus = "未开启录音或文字推送"
    @Published private(set) var pendingCaptureFinalizations = 0
    @Published private(set) var recordingRecoveryBusy = false
    // Never recover a checkpoint created or modified during this app launch.
    let recordingRecoveryCutoff = Date().addingTimeInterval(-5)
    func recoverEmergencyRecording(_ candidate: EmergencyRecordingRecovery.Candidate) {
        guard !recordingRecoveryBusy, !appUpdating, pendingCaptureFinalizations == 0,
              !liveVoiceActive, !liveVoiceStarting, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        recordingRecoveryBusy = true
        let cutoff = recordingRecoveryCutoff
        Task { [weak self] in
            let succeeded = await Task.detached(priority: .utility) {
                EmergencyRecordingRecovery.restore(candidate, root: LocalCallCapture.directory, before: cutoff)
            }.value
            guard let self else { return }
            self.recordingRecoveryBusy = false
            self.alertText = succeeded ? "已恢复本机应急录音，原始片段仍保留，未转发" : "未能恢复应急录音，原始文件未删除"
            self.log(succeeded ? .info : .warn, .audio, "应急录音人工恢复结果",
                details: ["stage": succeeded ? "CHECKPOINT_RECOVERED_LOCAL_ONLY" : "CHECKPOINT_RECOVERY_FAILED"])
        }
    }
    private lazy var directBridgeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 3
        return URLSession(configuration: config)
    }()
    @Published private(set) var recordingRetentionDays = RecordingMaintenancePolicy.normalized(
        UserDefaults.standard.integer(forKey: "SIMAI_RECORDING_RETENTION_DAYS"))
    private var nextRecordingMaintenance = Date.distantPast
    private var recordingMaintenanceBusy = false
    func setRecordingRetentionDays(_ days: Int) {
        recordingRetentionDays = RecordingMaintenancePolicy.normalized(days)
        UserDefaults.standard.set(recordingRetentionDays, forKey: "SIMAI_RECORDING_RETENTION_DAYS")
        nextRecordingMaintenance = .distantPast
    }
    private func maintainRecordingsIfNeeded() {
        guard recordingRetentionDays > 0, !recordingMaintenanceBusy,
              Date() >= nextRecordingMaintenance, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState == "IDLE" else { return }
        let days = recordingRetentionDays
        nextRecordingMaintenance = Date().addingTimeInterval(3600)
        recordingMaintenanceBusy = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                CallRecordingMaintenance.moveExpiredToTrash(root: LocalCallCapture.directory, days: days)
            }.value
            guard let self else { return }
            self.recordingMaintenanceBusy = false
            if result.moved > 0 || result.failed > 0 {
                self.log(result.failed > 0 ? .warn : .info, .diagnostic, "到期录音清理完成",
                    details: ["movedToTrash": String(result.moved), "failed": String(result.failed)])
            }
        }
    }
    func openLocalRecordings() {
        let url = LocalCallCapture.directory
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(url)
        } catch { alertText = "无法打开本地录音目录" }
    }
    private var localReceptionEngine: LocalReceptionEngine?
    private var localEngineGeneration = UUID()
    private var localRingSession = ""
    private var localRingSequence = 0
    private var manualLocalRingSession = ""
    private var manualLocalRingSequence = 0
    private var lastLocalReceptionBlock = ""
    private var lastWiFiReadinessLog = ""
    private var localCallAudioRequested = false
    private var localAudioAttemptedForRing = false
    @Published var voiceSessionPrepared = false
    @Published var useEmbeddedVoiceBrowser =
        UserDefaults.standard.object(forKey: "SIMAI_EMBEDDED_VOICE_MODE") as? Bool ?? true
    @Published var embeddedVoiceCaptureActive = false
    @Published var embeddedVoiceStatus = "内嵌 ChatGPT Voice 未启用；登录后将通过 WebKit 验证麦克风采集"
    @Published var autoCallStatus = "自动接听已设为默认，但需要先准备可用的语音会话，避免来电被接起后无人回答"
    @Published var liveBridgeLastSync: Date?
    @Published var adbTransportHealth = "尚未检查"
    @Published var adbShellHealth = "尚未检查"
    @Published var adbForwardHealth = "尚未检查"
    @Published var adbBridgeHealthDetail = "锁屏后可点击「诊断连接层」"
    @Published var adbBridgeHealthChecking = false
    @Published var liveCallEvents: [String] = []
    @Published var liveVoiceStatus = "尚未开始实时语音桥接"
    @Published var liveVoiceStarting = false
    @Published var liveVoiceActive = false
    @Published var liveVoiceMicrophoneEnabled = false
    @Published var chatGPTVoiceRouteEnabled = false
    @Published var chatGPTVoiceRouteStatus = "尚未开启（仅将电话下行送入 ChatGPT）"
    @Published var chatGPTVoiceRouteDropped = 0
    private var monitorSelectionIsAutomatic = false
    @Published var selectedVoiceMonitorOutputID = "" {
        didSet {
            // A temporary Bluetooth/HDMI disconnect must NOT overwrite the
            // user's saved physical monitor UID with a fallback speaker.
            if !monitorSelectionIsAutomatic && !selectedVoiceMonitorOutputID.isEmpty {
                AudioInspector.saveMonitorSelection(selectedVoiceMonitorOutputID)
            }
        }
    }
    /// Prefer route isolation inside our WKWebView. Do not globally replace
    /// the Mac speaker when the user is watching videos or using other apps.
    @Published var isolatedChatGPTOutputEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_ISOLATED_WEB_OUTPUT") as? Bool ?? false
    @Published var automaticGPTOutputEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_AUTO_GPT_OUTPUT") as? Bool ?? true
    @Published var automaticGPTOutputStatus = "自动虚拟音频路由待命；GPT 输入 BlackHole 2ch、输出 BlackHole 16ch"
    @Published var blackHoleInstallerBusy = false
    @Published var blackHoleInstallerStatus = "检测 BlackHole 2ch / 16ch 状态后可直接获取官方安装程序，无需 Homebrew"
    @Published var aiReplyMonitorEnabled = false
    @Published var allowCallerMonitorDuringAI =
        UserDefaults.standard.bool(forKey: "SIMAI_MIX_CALLER_AND_GPT_LOCAL")
    @Published var aiReplyToPhoneEnabled = false
    @Published var aiReplyReturnStatus = "尚未启动 GPT 回复监听"
    @Published var aiReplyReceivedFrames = 0
    @Published var aiReplyMonitorDropped = 0
    @Published var aiReplyUplinkUnderflow = 0
    @Published var aiReplyPeakRMS = 0.0
    private var warnedSilentGPTReturn = false
    private var recentCallerSignalAt = Date.distantPast
    private var recentReplySignalAt = Date.distantPast
    private var voiceRecovery = VoiceRecoveryPolicy()
    private var userStoppedReceptionForCall = false
    private var voiceRecoveryDeadline: Date?
    private var gptTransportRecovering = false
    private var gptInputRebindAttempted = false
    private var gptInputRebindAt = Date.distantPast
    private var nextCallWebhookDrainAt = Date.distantPast
    private var voiceRecoveryStartedAt = Date.distantPast
    private var ranBlackHoleInputProbe = false
    @Published var blackHoleActualInputStatus = "尚未验证 BlackHole 2ch 输入回环"
    @Published var liveVoiceRxFrames = 0
    private var livePhysicalRenderFrames = 0
    private var liveVirtualRenderFrames = 0
    private var liveDownlinkPeakRMS = 0.0
    @Published var liveVoiceTxFrames = 0
    @Published var liveVoiceDropFrames = 0
    @Published var liveVoiceMicUnderflows = 0
    @Published var liveVoiceMicOverflows = 0
    @Published var liveVoiceUplinkLateFrames = 0
    @Published var liveVoiceMicBufferedMs = 0
    @Published var liveVoiceHandshakeAttempts = 0
    @Published var feishuWebhookDraft = ""
    @Published var feishuSigningSecretDraft = ""
    @Published var feishuForwardEnabled = true
    @Published var feishuSavedOnMac = false
    @Published var feishuSyncBusy = false
    @Published var feishuSyncStatus = "尚未配置Webhook"
    // A one-shot restore after an explicitly requested APK installation.
    // Do not transfer old credentials to a newly paired phone.
    private var pendingFeishuRestore: (trustGeneration: Int, expires: Date)?
    @Published var selectedADBPath = UserDefaults.standard.string(forKey: "SIMAI_ADB_PATH") ?? ""
    @Published var cleanupPreviewText = ""
    @Published var isAudioTestRunning = false
    @Published var alertText: String?
    @Published var reproductionNotes = ""
    @Published var exportOpen = false

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    @Published private(set) var phoneDiagnosticsCollecting = false
    @Published private(set) var phoneDiagnosticsStatus = "导出时自动读取手机日志"
    @Published private(set) var phoneDiagnosticsPreview = ""
    func readPhoneDiagnostics() {
        guard !phoneDiagnosticsCollecting, !liveVoiceActive, !liveVoiceStarting, !adbInstalling,
              !answerCallBusy, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else {
            phoneDiagnosticsStatus = "通话中或正在执行其他诊断，暂不可读取"; return
        }
        phoneDiagnosticsCollecting = true
        phoneDiagnosticsStatus = "正在读取手机诊断…"
        let path = selectedADBPath, serial = bridgeLink?.serial
        let wireless = useShizukuWiFi ? shizukuTransport : nil
        let wifiSelected = useShizukuWiFi
        Task { [weak self] in
            let report: AndroidDiagnosticReport
            if wifiSelected {
                if let wireless { report = await wireless.collectPhoneDiagnostics() }
                else { report = AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_NOT_CONNECTED") }
            } else {
                report = await Task.detached(priority: .utility) {
                    ADBInspector.collectPhoneDiagnostics(at: path, expectedSerial: serial)
                }.value
            }
            guard let self else { return }
            self.phoneDiagnosticsCollecting = false
            self.phoneDiagnosticsStatus = "手机日志：\(report.events.count) 条 · \(report.collection["status"] ?? "UNKNOWN")"
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(report) {
                self.phoneDiagnosticsPreview = String(decoding: data, as: UTF8.self)
            }
        }
    }
    private let logger = Logger(subsystem: "com.simai.assistant", category: "diagnostics")
    private let logs: LogStore
    private var audioInspector = AudioInspector()
    private let voiceOutputRouter = AutoVoiceOutputRouter()
    private let voiceInputRouter = AutoVoiceInputRouter()
    let embeddedVoiceBrowser = EmbeddedChatGPTVoiceBrowser()
    private var embeddedVoiceWindow: NSWindow?
    private var embeddedVoiceWindowOpenedByUser = false
    private var idleOwnedVoiceCleanupAfter: Date?

    /// Application-owned browser window. Unlike the old Dashboard.onReceive,
    /// this stays available while the diagnostics window is closed or a
    /// video is playing full-screen. Only manual opens activate the Mac app.
    func showEmbeddedVoiceWindow(activate: Bool = true) {
        if activate {
            embeddedVoiceWindowOpenedByUser = true
            idleOwnedVoiceCleanupAfter = nil
        }
        let window: NSWindow
        if let existing = embeddedVoiceWindow {
            window = existing
        } else {
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false)
            created.title = "ChatGPT Voice · 内嵌浏览器"
            created.isReleasedWhenClosed = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            created.contentView = NSHostingView(rootView:
                EmbeddedChatGPTVoiceWindow(browser: embeddedVoiceBrowser)
                    .environmentObject(self))
            created.center()
            embeddedVoiceWindow = created
            window = created
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            // Do not steal focus from the video player; WebKit still has a
            // live, on-screen NSView for the Voice start button and WebRTC.
            window.orderFront(nil)
        }
        embeddedVoiceBrowser.loadIfNeeded()
        prepareAutomaticGPTInput()
    }

    func hideEmbeddedVoiceWindow(force: Bool = false) {
        // User-opened login/debug pages survive ringing timeouts. However,
        // a real auto-answered phone call must always close its Voice window
        // when the PSTN audio stream ends, even if that window was previously
        // opened manually. Hiding BEFORE releasing WebKit prevents the old
        // visible white-page regression.
        guard force || !embeddedVoiceWindowOpenedByUser else { return }
        embeddedVoiceWindow?.orderOut(nil)
        if force { embeddedVoiceWindowOpenedByUser = false }
    }

    /// End only a call that SIM AI actually auto-answered. This is a local
    /// safety shutdown; it never sends a blind Android end-call command and
    /// never clears ChatGPT cookies or other user login data.
    private func endAutoAnsweredVoiceBrowser(reason: String) {
        guard useEmbeddedVoiceBrowser else { return }
        voiceStopCheckGeneration += 1
        incomingVoicePending = false
        incomingVoiceDeadline = nil
        incomingPreflightPassed = false
        incomingVoiceBlockedUntilIdle = (livePhoneState != "IDLE")
        autoVoiceCaptureObserved = false
        automaticAnswerAcknowledged = false
        automaticAnswerRequested = false
        resumeAIForwardAfterVoicePause = false
        resumeAIForwardAfterIsolationRestored = false
        resumeAIForwardAfterMicrophoneRestored = false
        voiceSessionPrepared = false
        autoStartedWebVoiceForRing = false
        autoCallState.reset()
        hideEmbeddedVoiceWindow(force: true)
        embeddedVoiceBrowser.preservePageAfterCall(reason: reason)
        embeddedVoiceBrowser.stopVoiceSessionIfActive()
        idleOwnedVoiceCleanupAfter = Date().addingTimeInterval(8)
        log(.info, .audio, "已在手机通话结束后停止 Voice 采集并保留页面就绪状态",
            details: ["reason": reason])
    }
    private let microphoneProbe = MicrophoneLevelProbe()
    private var voiceStream: PhoneAudioStream?
    private var autoCallState = AutoCallStateMachine()
    private var autoCallAudioRequested = false
    private var incomingVoicePending = false
    /// The current ringing session owns this WebKit Voice page even if the
    /// Android answer response was lost. It is safe to close on real IDLE.
    private var autoStartedWebVoiceForRing = false
    // Hand-answered calls may still route PCM, but may NEVER gain the
    // automatic-hangup authority reserved for acknowledged AI answers.
    private var observedRingingSession = ""
    private var observedRingingSequence = 0
    private var observedConnectionSession = ""
    private var observedConnectionSequence = -1
    private var observedConnectionUptime: TimeInterval?
    private var estimatedConnectionUptime: TimeInterval?
    private var manualPickupFromTrackedRing = false
    private var manualPickupPCMStarts = 0
    private var manualPickupPCMRetryAfter = Date.distantPast
    private var incomingVoiceBlockedUntilIdle = false
    private var incomingPreflightRunning = false
    private var incomingPreflightPassed = false
    private var incomingVoiceDeadline: Date?
    private var previousObservedPhoneState = ""
    // A hang-up is permitted only for this app's acknowledged auto-answer.
    // The Android service independently checks its current session/sequence.
    private var automaticAnswerRequested = false
    private var automaticAnswerAcknowledged = false
    private var automaticAnswerSession = ""
    private var automaticOffhookSequence = 0
    private var autoVoiceCaptureObserved = false
    private var voiceStopCheckGeneration = 0
    private var autoHangupBusy = false
    private var autoHangupAttempted = false
    private var resumeAIForwardAfterVoicePause = false
    private var resumeAIForwardAfterIsolationRestored = false
    private var resumeAIForwardAfterMicrophoneRestored = false
    private var voiceSessionID = ""
    private var pendingBlackHoleInstallChannels: Int?
    private var bridgeTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var nextADBScanAt = Date.distantPast
    private var adbScanGeneration = 0
    private var adbScanSignature = ""
    private var adbWasAuthorized = false
    private var bridgeLink: ADBBridgeLink?
    private var bridgeBusy = false
    private var bridgeCursor = PhoneBridgeCursor()
    private var bridgeGeneration = 0
    private var bridgeUsingFileFallback = false
    private var lastAndroidAnswerPermission: Bool?
    private var orderedAnswerReplyAvailable = false
    private var lastAndroidAnswerDiagnostic = ""
    private var stateMismatch = CallStateMismatchTracker()
    private var pendingAudioClose: (session: String, sequence: Int, at: TimeInterval, rx: Int, tx: Int)?
    private var nextHTTPRecoveryAttempt = Date.distantPast
    private var bridgeRetryAfter = Date.distantPast
    private var bridgeConsecutiveFailures = 0
    private var adbTransientMissingScans = 0
    private var nextBridgeForwardAttempt = Date.distantPast
    private var lastDefaultOutputID = ""
    private var nextPhoneMonitorWakeAt = Date.distantPast
    private var startupBridgeGraceUntil = Date().addingTimeInterval(30)
    private(set) var sessionID = UUID().uuidString
    private(set) var lastError: DiagnosticEvent?

    init() {
        let appSupport = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("SIM-AI-Assistant/logs", isDirectory: true)
        if let primary = try? LogStore(directory: appSupport) {
            logs = primary
        } else {
            // Explicitly use an ephemeral fallback if the user profile is not writable.
            let emergency = FileManager.default.temporaryDirectory.appendingPathComponent("SIMAI-emergency-\(UUID().uuidString)")
            logs = try! LogStore(directory: emergency)
        }
        events = (try? logs.readRecent(limit: 100)) ?? []
        if let saved = FeishuWebhookStore.load() {
            feishuWebhookDraft = saved.webhook
            feishuSigningSecretDraft = saved.signingSecret
            feishuForwardEnabled = saved.enabled
            feishuSavedOnMac = true
            feishuSyncStatus = "已从 Mac 钥匙串读取配置；如手机尚未同步，请点击同步"
        }
        log(.info, .system, "程序启动，诊断日志已初始化")
        // v0.4.32: macOS WebKit lacks Web Audio API setSinkId support (AudioContext.prototype.setSinkId is undefined).
        // Forcing WebKit output isolation prevents ChatGPT speech from entering BlackHole 16ch and breaks phone return.
        // Default to system output routing mode (AutoVoiceOutputRouter) which reliably routes audio to BlackHole 16ch
        // during calls and restores the user's physical monitor output on hangup.
        if !UserDefaults.standard.bool(forKey: "SIMAI_OUTPUT_ROUTER_MIGRATED_0432") {
            UserDefaults.standard.set(false, forKey: "SIMAI_ISOLATED_WEB_OUTPUT")
            UserDefaults.standard.set(false, forKey: "SIMAI_IsolatedChatGPTOutputEnabled")
            UserDefaults.standard.set(true, forKey: "SIMAI_OUTPUT_ROUTER_MIGRATED_0432")
            isolatedChatGPTOutputEnabled = false
            log(.info, .audio, "已自动优化音频路由为系统输出调度模式，确保 ChatGPT 语音双向互通")
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }

        let recoveredOutput = voiceOutputRouter.recoverPreviousSession()
        let recoveredInput = voiceInputRouter.recoverPreviousSession()
        if recoveredOutput == "ROUTE_RESTORED" || recoveredInput == "INPUT_RESTORED" {
            // Update the cached start-up defaults after crash recovery.
            audioInspector = AudioInspector()
        }
        if recoveredOutput != "ROUTE_NOT_OWNED" || recoveredInput != "INPUT_NOT_OWNED" {
            automaticGPTOutputStatus = "已检查上次异常结束的音频输入／输出，并尝试恢复"
            log(.info, .audio, "自动虚拟音频设备启动恢复",
                details: ["inputCode": recoveredInput, "outputCode": recoveredOutput])
        }
        embeddedVoiceBrowser.setIsolatedAudioOutputEnabled(isolatedChatGPTOutputEnabled)
        embeddedVoiceBrowser.onIsolatedMicrophoneChange = { [weak self] ready in
            guard let self, self.useEmbeddedVoiceBrowser else { return }
            if ready {
                self.log(.info, .audio, "已核验 ChatGPT 实际使用 BlackHole 2ch 输入")
                if (self.resumeAIForwardAfterMicrophoneRestored || self.resumeAIForwardAfterIsolationRestored) &&
                   self.liveVoiceActive && self.livePhoneState == "OFFHOOK" &&
                   self.automaticAnswerAcknowledged &&
                   self.voiceRecoveryDeadline == nil &&
                   self.aiReplyMonitorEnabled {
                    self.resumeAIForwardAfterMicrophoneRestored = false
                    self.resumeAIForwardAfterIsolationRestored = false
                    self.setAIReplyToPhone(true)
                }
                if self.incomingVoicePending && self.embeddedVoiceBrowser.microphoneActive &&
                   (!self.isolatedChatGPTOutputEnabled ||
                    self.embeddedVoiceBrowser.isolatedOutputReady) {
                    self.onEmbeddedVoiceCapture(true)
                }
            } else if self.liveVoiceActive && self.isolatedChatGPTOutputEnabled &&
                      self.aiReplyToPhoneEnabled {
                self.setAIReplyToPhone(false)
                self.resumeAIForwardAfterIsolationRestored = self.autoCallAudioRequested && self.automaticAnswerAcknowledged
                self.log(.warn, .audio, "ChatGPT 麦克风路由未验证，暂停电话 AI 回传",
                         details: ["reason": "GPT_INPUT_DEVICE_NOT_VERIFIED"])
            }
        }
        embeddedVoiceBrowser.onIsolatedOutputChange = { [weak self] ready in
            guard let self else { return }
            if ready {
                self.automaticGPTOutputStatus =
                    "ChatGPT 网页已配置输出到 BlackHole 16ch"
                if self.incomingVoicePending && self.embeddedVoiceBrowser.microphoneActive &&
                   self.embeddedVoiceBrowser.isolatedMicrophoneReady {
                    self.onEmbeddedVoiceCapture(true)
                }
                if (self.resumeAIForwardAfterIsolationRestored || self.resumeAIForwardAfterMicrophoneRestored) &&
                   self.liveVoiceActive && self.livePhoneState == "OFFHOOK" &&
                   self.automaticAnswerAcknowledged && self.voiceRecoveryDeadline == nil &&
                   self.aiReplyMonitorEnabled {
                    self.resumeAIForwardAfterIsolationRestored = false
                    self.resumeAIForwardAfterMicrophoneRestored = false
                    self.setAIReplyToPhone(true)
                }
            } else if self.isolatedChatGPTOutputEnabled {
                if self.aiReplyToPhoneEnabled {
                    self.setAIReplyToPhone(false)
                    self.resumeAIForwardAfterIsolationRestored = self.autoCallAudioRequested && self.automaticAnswerAcknowledged
                    self.log(.warn, .audio,
                        "网页隔离音频路由丢失，已暂停 GPT 电话回传",
                        details: ["reason": "ISOLATED_ROUTE_LOST"])
                }
                self.automaticGPTOutputStatus =
                    "网页隔离尚未就绪；上行回传已安全暂停"
            }
        }
        embeddedVoiceBrowser.onMicrophoneChange = { [weak self] active in
            self?.onEmbeddedVoiceCapture(active)
        }
        embeddedVoiceBrowser.onDiagnostic = { [weak self] code in
            guard let self else { return }
            self.log(.info, .audio, "内嵌 ChatGPT Voice 页面事件",
                     details: ["event": code])
        }
        refresh()
        startLiveSyncTimer()
        // Load the signed-in page ahead of calls without starting Voice or
        // opening the window. This avoids spending 10-15 ringing seconds on
        // navigation. Actual voice recording still requires ring/preflight.
        if localReceptionEnabled {
            useEmbeddedVoiceBrowser = false
            prepareLocalReception()
        } else if autoCallEnabled && useEmbeddedVoiceBrowser {
            if localFallbackEnabled || gptCaptureEnabled { prepareLocalReception() }
            embeddedVoiceBrowser.loadIfNeeded()
            log(.info, .audio, "自动值守已预载 ChatGPT 登录页面（未开启麦克风）",
                details: ["stage": "VOICE_PAGE_PREWARMED_IDLE"])
        }
    }

    var system: SystemSnapshot {
        SystemSnapshot(appVersion: version, build: buildNumber,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: Self.architecture)
    }

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    func log(_ level: DiagnosticLevel, _ module: DiagnosticModule, _ message: String,
             code: SIMErrorCode? = nil, details: [String: String] = [:]) {
        let event = DiagnosticEvent(sessionID: sessionID, level: level, module: module,
            code: code?.rawValue, message: message, details: details).sanitized()
        do { try logs.append(event) }
        catch { alertText = "无法写入本地诊断日志，请检查用户目录权限。" }
        events.insert(event, at: 0)
        if events.count > 150 { events = Array(events.prefix(150)) }
        if level == .error { lastError = event }
        switch level {
        case .debug: logger.debug("\(event.message, privacy: .private)")
        case .info: logger.info("\(event.message, privacy: .private)")
        case .warn: logger.warning("\(event.message, privacy: .private)")
        case .error: logger.error("\(event.message, privacy: .private)")
        }
    }

    /// Download the vendor's unmodified .pkg after user confirmation.
    /// The macOS Installer—not this application—requests administrator
    /// approval. No silent installation or privileged shell command.
    func openOfficialBlackHoleInstaller(channels: Int) {
        guard !blackHoleInstallerBusy, channels == 2 || channels == 16 else { return }
        refresh()
        if audio.devices.contains(where: {
            $0.displayName.caseInsensitiveCompare("BlackHole \(channels)ch") == .orderedSame
        }) {
            blackHoleInstallerStatus = "BlackHole \(channels)ch 已安装，无需重复安装"
            return
        }
        blackHoleInstallerBusy = true
        blackHoleInstallerStatus = "正在从开发者官网下载并验证 BlackHole \(channels)ch 官方安装包……"
        log(.info, .audio, "用户主动获取 BlackHole 官方安装程序",
            details: ["channels": "\(channels)"])
        Task { [weak self] in
            do {
                let file = try await OfficialBlackHoleInstaller.prepareOfficialInstaller(channels: channels)
                guard let self else { return }
                self.blackHoleInstallerBusy = false
                if NSWorkspace.shared.open(file) {
                    self.pendingBlackHoleInstallChannels = channels
                    self.blackHoleInstallerStatus = "BlackHole \(channels)ch 安装器已打开。请完成 macOS 管理员授权；程序会自动检测安装结果，可能仍需重启 Mac。"
                } else {
                    self.blackHoleInstallerStatus = "安装包已通过校验但系统安装器未打开。请检查 macOS 安全提示并重试。"
                }
            } catch {
                guard let self else { return }
                self.blackHoleInstallerBusy = false
                let reason: String
                if case OfficialBlackHoleInstaller.Failure.checksumMismatch = error {
                    reason = "官方安装包 SHA-256 不匹配；已拒绝安装。请检查官网是否更新了版本"
                } else if case OfficialBlackHoleInstaller.Failure.invalidResponse = error {
                    reason = "官网返回了无效下载响应"
                } else if case OfficialBlackHoleInstaller.Failure.oversizedFile = error {
                    reason = "官网文件大小异常，已拒绝安装"
                } else {
                    reason = "下载或访问安装包失败；请检查网络、官方网页与磁盘空间"
                }
                self.blackHoleInstallerStatus = reason
                self.log(.warn, .audio, "BlackHole 官方安装程序未能准备",
                    details: ["channels": "\(channels)", "category": "OFFICIAL_PKG_SETUP_FAILED"])
            }
        }
    }

    private func refreshPendingBlackHoleInstall() {
        guard let channels = pendingBlackHoleInstallChannels else { return }
        let snapshot = audioInspector.inspect()
        guard snapshot.devices.contains(where: {
            $0.displayName.caseInsensitiveCompare("BlackHole \(channels)ch") == .orderedSame
        }) else { return }
        pendingBlackHoleInstallChannels = nil
        audio = snapshot
        blackHoleInstallerStatus = "BlackHole \(channels)ch 已被 macOS 识别，可直接使用自动声音路由"
        log(.info, .audio, "已检测到新安装的虚拟音频设备",
            details: ["channels": "\(channels)"])
    }

    func refresh() {
        audio = audioInspector.inspect()
        // A playback device can change while watching video (Bluetooth,
        // HDMI, AirPlay). CoreAudio numeric IDs are not stable. Prefer the
        // saved physical hardware UID, otherwise use a real output device
        // with an actual stream. Never select a microphone as the monitor.
        if let newOutput = audio.devices.first(where: { $0.isDefaultOutput })?.id {
            if !lastDefaultOutputID.isEmpty && newOutput != lastDefaultOutputID {
                log(.info, .audio, "检测到 macOS 外部默认输出设备变化（本应用未修改）",
                    details: ["reason": "SYSTEM_DEFAULT_OUTPUT_CHANGED_EXTERNALLY"])
            }
            lastDefaultOutputID = newOutput
        }
        if let recommended = AudioInspector.recommendedMonitorOutput(
            from: audio, previousID: selectedVoiceMonitorOutputID
        ), recommended != selectedVoiceMonitorOutputID {
            monitorSelectionIsAutomatic = true
            selectedVoiceMonitorOutputID = recommended
            monitorSelectionIsAutomatic = false
            log(.info, .audio, "已自动恢复有效的 Mac 通话监听设备",
                details: ["selection": "PHYSICAL_OUTPUT_UID_OR_FALLBACK"])
        }
        if audio.microphonePermission == "已拒绝" {
            log(.warn, .audio, "麦克风权限被拒绝", code: .microphoneDenied)
        }
    }


    /// Enable only after the owner chooses to sign in to chatgpt.com in
    /// the app. Voice launches are UI experiments, not an official API.
    func setEmbeddedVoiceBrowserEnabled(_ enabled: Bool) {
        if enabled && localReceptionEnabled { return }
        useEmbeddedVoiceBrowser = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_EMBEDDED_VOICE_MODE")
        if enabled {
            embeddedVoiceStatus = "轻量待命：只在手动打开或来电时加载 ChatGPT 网页"
        } else {
            incomingVoicePending = false
            incomingVoiceDeadline = nil
            embeddedVoiceBrowser.releaseForIdle()
            embeddedVoiceCaptureActive = false
            voiceSessionPrepared = false
            autoCallState.reset()
            if aiReplyToPhoneEnabled { stopGPTTwoWayPhoneBridge() }
            if !liveVoiceActive { restoreAutomaticGPTOutput(forceInput: true) }
            embeddedVoiceStatus = "内嵌模式已关闭；不控制浏览器或其网站登录状态"
        }
    }

    func setEmbeddedVoiceAutoStart(_ enabled: Bool) {
        embeddedVoiceBrowser.setAutomaticVoiceButton(enabled)
        embeddedVoiceStatus = enabled
            ? "自动启动实验已开启，网页加载后可尝试识别 Voice 按钮"
            : "自动点击已关闭，可在窗口中手动点击 Voice"
    }

    func tryStartEmbeddedVoice() {
        guard useEmbeddedVoiceBrowser else {
            embeddedVoiceStatus = "请先启用内嵌 ChatGPT Voice 模式"
            return
        }
        refresh()
        guard prepareAutomaticGPTOutput() else {
            embeddedVoiceStatus = "虚拟麦克风或扬声器未就绪；没有点击网页 Voice"
            return
        }
        embeddedVoiceBrowser.attemptVoiceStart()
    }

    private func onEmbeddedVoiceCapture(_ active: Bool) {
        embeddedVoiceCaptureActive = active
        guard useEmbeddedVoiceBrowser, !localFallbackForCurrentRing, !gptTransportRecovering,
              !userStoppedReceptionForCall else { return }
        if active {
            voiceStopCheckGeneration += 1
            if automaticAnswerAcknowledged { autoVoiceCaptureObserved = true }
            if voiceRecoveryDeadline == nil && resumeAIForwardAfterVoicePause &&
               automaticAnswerAcknowledged && livePhoneState == "OFFHOOK" &&
               liveVoiceActive && aiReplyMonitorEnabled &&
               embeddedVoiceBrowser.isolatedMicrophoneReady &&
               (!isolatedChatGPTOutputEnabled ||
                embeddedVoiceBrowser.isolatedOutputReady) {
                resumeAIForwardAfterVoicePause = false
                setAIReplyToPhone(true)
                log(.info, .audio, "Voice 恢复采集，恢复已授权的 GPT 电话回传")
            }
            embeddedVoiceStatus = "WebKit 已采集麦克风；电话实测才能确认 GPT 听懂语音"
            if incomingVoicePending && incomingPreflightPassed &&
               embeddedVoiceBrowser.isolatedMicrophoneReady &&
               (!isolatedChatGPTOutputEnabled ||
                embeddedVoiceBrowser.isolatedOutputReady) &&
               (livePhoneState == "RINGING" ||
                (livePhoneState == "OFFHOOK" && (manualPickupFromTrackedRing || automaticAnswerRequested || automaticAnswerAcknowledged))) &&
               !incomingVoiceBlockedUntilIdle {
                setVoiceSessionPrepared(true)
                if voiceSessionPrepared {
                    incomingVoicePending = false
                    incomingVoiceDeadline = nil
                    log(.info, .audio, "来电 Voice 与音频 HAL 预检已就绪",
                        details: ["stage": "VOICE_CAPTURE_READY_AFTER_PREFLIGHT"])
                    reactToAutomaticCallState(livePhoneState)
                }
            }
        } else {
            if automaticAnswerAcknowledged && autoVoiceCaptureObserved &&
               livePhoneState == "OFFHOOK" {
                // Mute the PSTN uplink immediately while WebKit is not
                // capturing, so unrelated desktop audio cannot leak during
                // the grace period. Restore only if the same Voice resumes.
                if aiReplyToPhoneEnabled {
                    setAIReplyToPhone(false)
                    resumeAIForwardAfterVoicePause = true
                }
                // A 4-second grace period avoids treating a temporary mute,
                // capture pause or WebKit hiccup as an ended Voice session.
                voiceSessionPrepared = false
                if voiceRecoveryDeadline != nil {
                    embeddedVoiceStatus = "正在恢复本次电话 Voice，暂不触发网页结束挂机"
                } else if embeddedVoiceBrowser.voiceSessionActuallyEnded {
                    scheduleAutomaticHangupAfterVoiceEnds()
                    embeddedVoiceStatus = "Voice 已结束，确认 4 秒后请求手机挂断"
                } else {
                    voiceStopCheckGeneration += 1
                    embeddedVoiceStatus = "Voice 麦克风暂时静音；不会误挂电话"
                }
                return
            }
            if voiceSessionPrepared || aiReplyToPhoneEnabled {
                log(.warn, .audio, "Voice 采集停止，撤销自动接听及 GPT 回传",
                    details: ["reason": "VOICE_CAPTURE_LOST"])
            }
            embeddedVoiceStatus = "Voice 麦克风未采集；自动接听未就绪"
            voiceSessionPrepared = false
            autoCallState.reset()
            if aiReplyToPhoneEnabled { stopGPTTwoWayPhoneBridge() }
            if !liveVoiceActive && !incomingVoicePending {
                restoreAutomaticGPTOutput(forceInput: true)
            }
        }
    }

    private func checkIsolatedReturnSafety() {
        guard useEmbeddedVoiceBrowser && isolatedChatGPTOutputEnabled &&
              (liveVoiceActive || liveVoiceStarting) else { return }
        if aiReplyToPhoneEnabled &&
           (!isSystemOutputSafeForIsolatedReturn() ||
            !embeddedVoiceBrowser.isolatedOutputReady ||
            !embeddedVoiceBrowser.isolatedMicrophoneReady) {
            // Mute before touching devices. Never reopen a user-muted route.
            let outputSafe = isSystemOutputSafeForIsolatedReturn()
            let wasAutomatic = autoCallAudioRequested && automaticAnswerAcknowledged
            setAIReplyToPhone(false)
            resumeAIForwardAfterIsolationRestored = wasAutomatic
            if !outputSafe { _ = voiceOutputRouter.restore() }
            log(.warn, .audio, "独立 GPT 输出或输入未满足安全条件，已暂停电话回传",
                details: ["reason": outputSafe ? "ISOLATED_ROUTE_NOT_READY" : "VIDEO_AUDIO_LEAK_GUARD"])
        }
        if voiceRecoveryDeadline == nil && resumeAIForwardAfterIsolationRestored && autoCallAudioRequested &&
           automaticAnswerAcknowledged && liveVoiceActive && livePhoneState == "OFFHOOK" &&
           aiReplyMonitorEnabled && chatGPTVoiceRouteEnabled &&
           embeddedVoiceBrowser.microphoneActive && embeddedVoiceBrowser.isolatedMicrophoneReady &&
           embeddedVoiceBrowser.isolatedOutputReady && isSystemOutputSafeForIsolatedReturn() {
            setAIReplyToPhone(true)
            if aiReplyToPhoneEnabled {
                resumeAIForwardAfterIsolationRestored = false
                log(.info, .audio, "GPT 独立输入输出重新核验通过，恢复本次自动通话回传",
                    details: ["reason": "ISOLATED_RETURN_RECOVERED"])
            }
        }
    }

    /// At most one restart per auto-answered call. Keep the Android PCM stream
    /// and the call identity; never recover a manually answered or muted call.
    private func tryLocalFallbackDuringCall() -> Bool {
        guard localSpeechApproved, localFallbackEnabled, !localFallbackForCurrentRing, autoCallEnabled,
              automaticAnswerAcknowledged, autoCallAudioRequested, livePhoneState == "OFFHOOK",
              automaticAnswerSession == bridgeCursor.session,
              automaticOffhookSequence == bridgeCursor.lastSequence,
              automaticOffhookSequence > 0, liveVoiceActive,
              localReceptionReady, let engine = localReceptionEngine, engine.isReady,
              let stream = voiceStream, stream.takeOverWithLocalReception(engine) else { return false }
        localFallbackForCurrentRing = true
        localCallAudioRequested = true
        localAudioAttemptedForRing = true
        autoCallAudioRequested = false
        voiceStopCheckGeneration += 1
        resumeAIForwardAfterVoicePause = false
        resumeAIForwardAfterIsolationRestored = false
        resumeAIForwardAfterMicrophoneRestored = false
        aiReplyToPhoneEnabled = false; aiReplyMonitorEnabled = false
        chatGPTVoiceRouteEnabled = false; liveVoiceMicrophoneEnabled = false
        voiceSessionPrepared = false; autoStartedWebVoiceForRing = false
        embeddedVoiceBrowser.stopVoiceSessionIfActive()
        hideEmbeddedVoiceWindow()
        restoreAutomaticGPTOutput(forceInput: true)
        liveVoiceStatus = "本地备用接待已接管原有电话 PCM"
        autoCallStatus = "GPT 恢复失败，本地接待继续当前通话"
        log(.warn, .audio, "本地备用接待已接管当前通话，无需重连 ADB", details: ["stage": "LOCAL_FALLBACK_IN_CALL"])
        return true
    }
    private func checkGPTRecovery() {
        guard useEmbeddedVoiceBrowser, isolatedChatGPTOutputEnabled, !localFallbackForCurrentRing,
              !userStoppedReceptionForCall, !gptTransportRecovering, autoCallAudioRequested, automaticAnswerAcknowledged,
              livePhoneState == "OFFHOOK", liveVoiceActive,
              embeddedVoiceBrowser.automaticVoiceButtonEnabled,
              !autoHangupAttempted else { return }
        let now = Date()
        let ready = embeddedVoiceBrowser.microphoneActive &&
            embeddedVoiceBrowser.isolatedMicrophoneReady && embeddedVoiceBrowser.isolatedOutputReady &&
            isSystemOutputSafeForIsolatedReturn()
        if let deadline = voiceRecoveryDeadline {
            if now >= deadline {
                voiceRecoveryDeadline = nil
                log(.warn, .audio, "GPT 音频自动恢复超时", details: ["reason": "GPT_RECOVERY_TIMEOUT"])
                if !tryLocalFallbackDuringCall() { requestAutomaticHangup(reason: "GPT_RECOVERY_TIMEOUT") }
                return
            }
            if ready && now.timeIntervalSince(voiceRecoveryStartedAt) >= 2 {
                if !chatGPTVoiceRouteEnabled || !aiReplyMonitorEnabled { enableGPTTwoWayPhoneBridge() }
                else if !aiReplyToPhoneEnabled { setAIReplyToPhone(true) }
                if aiReplyToPhoneEnabled && recentReplySignalAt > voiceRecoveryStartedAt {
                    voiceRecoveryDeadline = nil
                    voiceRecovery.resetObservation()
                    log(.info, .audio, "GPT 恢复后已检测到实际返回声音", details: ["stage": "GPT_RECOVERY_AUDIO_PRESENT"])
                }
            } else {
                embeddedVoiceBrowser.healthCheck { [weak self] in
                    guard let self else { return false }
                    return self.voiceRecoveryDeadline != nil && self.prepareAutomaticGPTOutput()
                }
            }
            return
        }
        guard aiReplyMonitorEnabled || chatGPTVoiceRouteEnabled || voiceRecovery.hasAttempted == false else { return }
        let speakingRecently = now.timeIntervalSince(recentCallerSignalAt) <= 2
        let persistentInputFailure = gptInputRebindAttempted && now.timeIntervalSince(gptInputRebindAt) >= 5 && recentReplySignalAt < gptInputRebindAt
        let replyingRecently = now.timeIntervalSince(recentReplySignalAt) <= 3
        guard voiceRecovery.observe(routeReady: ready && !persistentInputFailure, callerRecentlyAudible: speakingRecently,
                                    replyRecentlyAudible: replyingRecently, now: now) else { return }
        if aiReplyToPhoneEnabled { setAIReplyToPhone(false) }
        voiceStopCheckGeneration += 1
        voiceRecoveryStartedAt = now
        voiceRecoveryDeadline = now.addingTimeInterval(25)
        autoCallStatus = "检测到 GPT 音频异常，正在自动重建 Voice（仅一次）"
        log(.warn, .audio, "自动重建当前 GPT Voice 会话", details: ["reason": "GPT_RECOVERY_RESTART"])
        embeddedVoiceBrowser.restartVoiceForRecovery()
    }

    private func checkEmbeddedVoiceHealth() {
        guard useEmbeddedVoiceBrowser, !localFallbackForCurrentRing, !gptTransportRecovering,
              !userStoppedReceptionForCall else { return }
        // Never auto-start Voice merely because a WebKit page is loaded at idle.
        guard incomingVoicePending else {
            if liveVoiceActive || (automaticAnswerAcknowledged &&
                                   livePhoneState == "OFFHOOK") {
                // ChatGPT can recreate its WebRTC/audio elements AFTER the
                // call connects. Keep validating both the microphone and
                // remote sound sink for the entire call, not only at startup.
                embeddedVoiceBrowser.checkMicrophoneCapture()
                embeddedVoiceBrowser.checkActualMicrophoneRouting()
                if isolatedChatGPTOutputEnabled {
                    embeddedVoiceBrowser.routeCurrentVoiceAudioIfNeeded()
                }
                checkGPTRecovery()
            }
            return
        }
        if livePhoneState != "RINGING" &&
           !(livePhoneState == "OFFHOOK" && (manualPickupFromTrackedRing || automaticAnswerRequested || automaticAnswerAcknowledged)) {
            // ADB may disconnect during a ringing session. Do not leave
            // a live browser or virtual audio route running indefinitely.
            incomingVoicePending = false
            incomingVoiceBlockedUntilIdle = true
            incomingPreflightPassed = false
            incomingVoiceDeadline = nil
            embeddedVoiceBrowser.preservePageAfterCall(reason: "RINGING_LOST")
            restoreAutomaticGPTOutput(forceInput: true)
            log(.warn, .audio, "来电监听中断，保留 ChatGPT 页面并放弃本次接听",
                details: ["reason": "VOICE_RINGING_STATE_LOST"])
            return
        }
        // WebKit's microphone and route callbacks can arrive in either order.
        // Re-evaluate their actual current state every poll, not just on an edge.
        if incomingPreflightPassed && embeddedVoiceBrowser.microphoneActive &&
           embeddedVoiceBrowser.isolatedMicrophoneReady &&
           (!isolatedChatGPTOutputEnabled || embeddedVoiceBrowser.isolatedOutputReady) {
            onEmbeddedVoiceCapture(true)
            if !incomingVoicePending { return }
        }
        if let deadline = incomingVoiceDeadline, Date() >= deadline {
            incomingVoicePending = false
            incomingVoiceBlockedUntilIdle = true
            incomingPreflightPassed = false
            voiceSessionPrepared = false
            embeddedVoiceStatus = "Voice 启动超时：本次来电不自动接听"
            log(.warn, .audio, "按需启动 Voice 超时，放弃本次接听",
                details: ["reason": "ON_DEMAND_VOICE_TIMEOUT"])
            if tryLocalFallbackBeforeAnswer(reason: "VOICE_START_TIMEOUT") { return }
            embeddedVoiceBrowser.preservePageAfterCall(reason: "TIMEOUT")
            restoreAutomaticGPTOutput(forceInput: true)
            return
        }
        guard incomingPreflightPassed else { return }
        embeddedVoiceBrowser.healthCheck { [weak self] in
            guard let self else { return false }
            return self.incomingVoicePending && self.incomingPreflightPassed &&
                   (self.livePhoneState == "RINGING" ||
                    (self.livePhoneState == "OFFHOOK" &&
                     self.manualPickupFromTrackedRing))
        }
        embeddedVoiceBrowser.checkMicrophoneCapture()
    }

    /// While a call rings, first verify the HAL output can actually render
    /// PCM on both the physical monitor and BlackHole 2ch. Only then load
    /// the official Voice page and attempt to start its Voice UI.
    private func beginOnDemandVoiceForRinging() {
        idleOwnedVoiceCleanupAfter = nil
        guard autoCallEnabled && useEmbeddedVoiceBrowser,
              !incomingVoiceBlockedUntilIdle, !incomingVoicePending,
              !incomingPreflightRunning && !voiceSessionPrepared else { return }
        incomingVoiceBlockedUntilIdle = false
        embeddedVoiceBrowser.resetStartAttemptThrottle()
        refresh()
        let problems = automaticVoiceReadinessIssues()
        if !problems.isEmpty {
            autoCallStatus = "本次未自动接听：" + problems.joined(separator: "；")
            _ = tryLocalFallbackBeforeAnswer(reason: "GPT_READINESS_FAILED")
            return
        }
        guard prepareAutomaticGPTOutput() else {
            autoCallStatus = "本次未自动接听：虚拟音频路由准备失败"
            _ = tryLocalFallbackBeforeAnswer(reason: "GPT_ROUTE_FAILED")
            return
        }
        incomingVoicePending = true
        incomingVoiceDeadline = Date().addingTimeInterval(30)
        incomingPreflightRunning = true
        incomingPreflightPassed = false
        autoCallStatus = "检测到来电：正在验证声音输出，然后启动 Voice"
        let monitor = UInt32(selectedVoiceMonitorOutputID)
        let ringSession = observedRingingSession
        let ringSequence = observedRingingSequence
        Task.detached(priority: .userInitiated) { [weak self] in
            let code = PhoneAudioStream.preflightOutputs(physicalOutputID: monitor)
            await MainActor.run {
                guard let self, self.observedRingingSession == ringSession,
                      self.observedRingingSequence == ringSequence else { return }
                self.incomingPreflightRunning = false
                guard self.incomingVoicePending else { return }
                guard self.livePhoneState == "RINGING" ||
                    (self.livePhoneState == "OFFHOOK" &&
                     self.manualPickupFromTrackedRing) else {
                    self.incomingVoicePending = false
                    self.restoreAutomaticGPTOutput(forceInput: true)
                    return
                }
                guard code == "PREFLIGHT_OK" else {
                    self.incomingVoicePending = false
                    self.incomingVoiceBlockedUntilIdle = true
                    self.voiceSessionPrepared = false
                    self.autoCallStatus = "未接听：音频实际渲染预检失败"
                    self.log(.warn, .audio, "来电前音频输出预检失败",
                             details: ["reason": code])
                    if !self.tryLocalFallbackBeforeAnswer(reason: "GPT_HAL_PREFLIGHT_FAILED") {
                        self.restoreAutomaticGPTOutput(forceInput: true)
                    }
                    return
                }
                self.incomingPreflightPassed = true
                self.autoCallStatus = "音频预检成功：正在加载网页并启动 Voice"
                self.autoStartedWebVoiceForRing = true
                self.showEmbeddedVoiceWindow(activate: false)
                self.embeddedVoiceBrowser.resetStartAttemptThrottle()
                self.embeddedVoiceBrowser.attemptVoiceStart()
                self.checkEmbeddedVoiceHealth()
            }
        }
    }

    /// This setting only arms an already running official Voice session.
    /// There is no official ChatGPT Plus API for unattended voice creation.
    func setIsolatedChatGPTOutputEnabled(_ enabled: Bool) {
        guard !liveVoiceActive && !liveVoiceStarting &&
              !incomingVoicePending else {
            automaticGPTOutputStatus = "当前通话运行中，请通话结束后切换声音隔离模式"
            return
        }
        isolatedChatGPTOutputEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_ISOLATED_WEB_OUTPUT")
        embeddedVoiceBrowser.setIsolatedAudioOutputEnabled(enabled)
        if enabled {
            // This program owned the legacy default route: restore it now.
            // Video, music and desktop sounds must continue on their own
            // system-selected speaker.
            _ = voiceOutputRouter.restore()
        }
        automaticGPTOutputStatus = enabled
            ? "独立音频模式：仅 ChatGPT 网页输出到 BlackHole 16ch，不改系统扬声器"
            : "传统全局模式：可能连视频声音一起切入 BlackHole，仅供兼容测试"
    }

    func setAutomaticGPTOutputEnabled(_ enabled: Bool) {
        automaticGPTOutputEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_AUTO_GPT_OUTPUT")
        if !enabled {
            // Preserve safe isolation if a call is already active: stop AI
            // uplink BEFORE returning desktop sound to a physical device.
            if aiReplyToPhoneEnabled || aiReplyMonitorEnabled || chatGPTVoiceRouteEnabled {
                stopGPTTwoWayPhoneBridge()
            } else {
                restoreAutomaticGPTOutput()
            }
            restoreAutomaticGPTOutput(forceInput: true)
            automaticGPTOutputStatus = "自动切换已关闭；不再修改系统输入和输出"
        } else {
            automaticGPTOutputStatus = "自动切换待命：GPT 麦克风 BlackHole 2ch、输出 BlackHole 16ch"
        }
    }

    /// Switch only after the user arms an existing official Voice session.
    /// This changes the OS default microphone; a browser with a pinned
    /// per-site microphone may not follow until the user changes it once.
    @discardableResult
    private func prepareAutomaticGPTInput() -> Bool {
        guard automaticGPTOutputEnabled else { return true }
        let code = voiceInputRouter.activate()
        switch code {
        case "INPUT_ACTIVE", "INPUT_ALREADY_MANAGED", "INPUT_ALREADY_SELECTED":
            automaticGPTOutputStatus = "GPT 默认麦克风已准备为 BlackHole 2ch；网页是否实际使用需在 Voice 中确认"
            if code == "INPUT_ACTIVE" {
                log(.info, .audio, "已将 macOS 默认麦克风切至 BlackHole 2ch",
                    details: ["routeCode": code])
            }
            return true
        default:
            automaticGPTOutputStatus = "GPT 虚拟麦克风配置失败（" + code + "）"
            log(.warn, .audio, "BlackHole 2ch 自动输入路由失败",
                details: ["reason": code])
            return false
        }
    }

    /// Safety: while we are capturing BlackHole 16ch for the caller,
    /// the system default output must NOT be BlackHole or a multi-output
    /// aggregate containing it. Otherwise a playing video could leak into
    /// the PSTN even if the ChatGPT webpage also has a per-page sink.
    private func isSystemOutputSafeForIsolatedReturn() -> Bool {
        let current = AudioInspector().inspect().devices.first(where: {
            $0.isDefaultOutput
        })
        guard let current else { return false }
        let name = current.displayName
        return !name.localizedCaseInsensitiveContains("BlackHole") &&
               !name.localizedCaseInsensitiveContains("aggregate") &&
               !name.localizedCaseInsensitiveContains("multi-output")
    }

    /// Configure both the OS microphone and output, fail closed when either
    /// side cannot be changed. No UI automation of official ChatGPT Voice.
    @discardableResult
    private func prepareAutomaticGPTOutput() -> Bool {
        guard automaticGPTOutputEnabled else {
            automaticGPTOutputStatus = "自动切换已关闭；GPT 输入和输出必须手动配置"
            return true
        }
        guard prepareAutomaticGPTInput() else { return false }
        if useEmbeddedVoiceBrowser && isolatedChatGPTOutputEnabled {
            // In isolated mode, never fall through to global output routing.
            // Before Voice starts, only prepare the input and physical output.
            // If a legacy app-owned route remains, restore it rather than
            // feeding unrelated system sound into the PSTN.
            _ = voiceOutputRouter.restore()
            refresh()
            guard isSystemOutputSafeForIsolatedReturn(),
                  AudioInspector.isUsableMonitorOutput(selectedVoiceMonitorOutputID) else {
                automaticGPTOutputStatus = "独立模式需要正常物理扬声器；不会全局切换输出"
                if !voiceSessionPrepared { _ = voiceInputRouter.restore() }
                return false
            }
            automaticGPTOutputStatus = embeddedVoiceBrowser.isolatedOutputReady
                ? "GPT 独立输出已核验；保留系统扬声器"
                : "物理输出已保留，等待 GPT 网页独立输出就绪"
            return true
        }
        let code = voiceOutputRouter.activate(physicalMonitorID: selectedVoiceMonitorOutputID)
        switch code {
        case "ROUTE_ACTIVE", "ROUTE_ALREADY_MANAGED", "ROUTE_ALREADY_VIRTUAL_MANUAL":
            refresh()
            automaticGPTOutputStatus = "默认麦克风 BlackHole 2ch、播放输出 BlackHole 16ch 已准备；音频输出已安全切换"
            log(.info, .audio, "电话 GPT 虚拟麦克风与播放输出已配置",
                details: ["input": "BLACKHOLE_2CH", "outputRouteCode": code])
            return true
        default:
            automaticGPTOutputStatus = "GPT 默认输出切换失败（" + code + "），已阻止自动接听"
            log(.warn, .audio, "GPT 输出路由不可用", details: ["reason": code])
            // Avoid leaving a virtual mic in use unless still armed.
            if !voiceSessionPrepared { _ = voiceInputRouter.restore() }
            return false
        }
    }

    /// Restores program-managed audio devices upon call termination.
    func restoreAutomaticGPTOutput(forceInput: Bool = false,
                                   userRequested: Bool = false) {
        let outputCode = voiceOutputRouter.restore()
        let holdMic = autoCallEnabled && automaticGPTOutputEnabled && !userRequested && !localReceptionEnabled && !forceInput
        let inputCode = holdMic ? "INPUT_HELD_FOR_AUTO_STANDBY"
            : (forceInput || !voiceSessionPrepared || userRequested)
                ? voiceInputRouter.restore() : "INPUT_KEPT_FOR_ARMED_VOICE"
        if outputCode == "ROUTE_RESTORED" || inputCode == "INPUT_RESTORED" {
            automaticGPTOutputStatus = "已恢复程序管理的声音设备"
            refresh()
        } else if outputCode == "ROUTE_USER_CHANGED_OUTPUT" || inputCode == "INPUT_USER_CHANGED" {
            automaticGPTOutputStatus = "检测到你已自行修改输入或输出，已保留该选择"
            refresh()
        } else if outputCode != "ROUTE_NOT_OWNED" && outputCode != "ROUTE_ISOLATED_UNTOUCHED" ||
                  !["INPUT_NOT_OWNED", "INPUT_KEPT_FOR_ARMED_VOICE",
                    "INPUT_HELD_FOR_AUTO_STANDBY"].contains(inputCode) {
            automaticGPTOutputStatus = "音频设备恢复状态：" + outputCode + "／" + inputCode
            refresh()
        }
        if !["ROUTE_NOT_OWNED", "ROUTE_ISOLATED_UNTOUCHED"].contains(outputCode) ||
           !["INPUT_NOT_OWNED", "INPUT_KEPT_FOR_ARMED_VOICE",
             "INPUT_HELD_FOR_AUTO_STANDBY"].contains(inputCode) {
            log(.info, .audio, "自动虚拟音频设备结束或回收",
                details: ["inputCode": inputCode, "outputCode": outputCode])
        }
    }

    func shutdownForAppExit() {
        localReceptionEngine?.stop()
        // Closing the app must stop forwarding caller audio before changing
        // the global sound device.
        // ADB forwards survive Mac process exit in the adb server. Release
        // only our own dynamic port synchronously before termination.
        bridgeTimer?.invalidate()
        bridgeTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let link = bridgeLink {
            ADBInspector.closeBridge(at: selectedADBPath, link: link)
            bridgeLink = nil
        }
        if liveVoiceStarting || liveVoiceActive { stopLiveVoice() }
        if aiReplyToPhoneEnabled || aiReplyMonitorEnabled || chatGPTVoiceRouteEnabled {
            stopGPTTwoWayPhoneBridge()
        }
        voiceSessionPrepared = false
        embeddedVoiceBrowser.releaseForIdle()
        hideEmbeddedVoiceWindow()
        restoreAutomaticGPTOutput(forceInput: true, userRequested: true)
    }

    /// A brief WebKit capture interruption must not hang up a caller.
    /// Android independently verifies both the originating bridge session
    /// and the exact OFFHOOK sequence before accepting the hang-up request.
    private func scheduleAutomaticHangupAfterVoiceEnds() {
        guard !userStoppedReceptionForCall, automaticAnswerAcknowledged && autoVoiceCaptureObserved &&
              livePhoneState == "OFFHOOK" &&
              embeddedVoiceBrowser.voiceSessionActuallyEnded &&
              !autoHangupAttempted, voiceRecoveryDeadline == nil else { return }
        voiceStopCheckGeneration += 1
        let generation = voiceStopCheckGeneration
        autoCallStatus = "Voice 已停止采集；正在确认是否结束电话（4 秒保护）"
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self else { return }
            guard self.voiceStopCheckGeneration == generation,
                  self.automaticAnswerAcknowledged,
                  self.livePhoneState == "OFFHOOK", self.voiceRecoveryDeadline == nil else { return }
            // Synchronize once; Voice could have resumed during this pause.
            self.embeddedVoiceBrowser.checkMicrophoneCapture()
            guard self.voiceStopCheckGeneration == generation,
                  !self.embeddedVoiceCaptureActive,
                  self.embeddedVoiceBrowser.voiceSessionActuallyEnded else { return }
            self.requestAutomaticHangup(reason: "VOICE_CAPTURE_ENDED")
        }
    }

    private func requestAutomaticHangup(reason: String) {
        guard !userStoppedReceptionForCall, automaticAnswerAcknowledged && !autoHangupBusy &&
              !autoHangupAttempted && livePhoneState == "OFFHOOK",
              automaticOffhookSequence > 0 &&
              !automaticAnswerSession.isEmpty &&
              bridgeCursor.session == automaticAnswerSession else {
            return
        }
        autoHangupBusy = true
        autoHangupAttempted = true
        let expectedSession = automaticAnswerSession
        let expectedSequence = automaticOffhookSequence
        let adb = selectedADBPath
        let existingLink = bridgeLink
        autoCallStatus = "Voice 已结束，正在请求手机挂断自动接听的电话……"
        log(.info, .call, "已触发 Voice 自动挂断保护",
            details: ["trigger": reason, "guard": "AUTO_ANSWER_SESSION_SEQUENCE"])
        Task { [weak self] in
            guard let self else { return }
            if self.useShizukuWiFi {
                defer { self.autoHangupBusy = false }
                guard self.automaticAnswerAcknowledged, self.livePhoneState == "OFFHOOK",
                      self.automaticAnswerSession == expectedSession,
                      self.automaticOffhookSequence == expectedSequence,
                      let transport = self.shizukuTransport else { return }
                do {
                    let (status, data) = try await transport.request("/call/hangup", method: "POST", session: expectedSession, sequence: expectedSequence)
                    let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    self.autoCallStatus = status == 200 && result?["result"] as? String == "hangup_requested"
                        ? "Shizuku 自动挂断请求成功" : "Shizuku 自动挂断未确认"
                } catch { self.autoCallStatus = "Shizuku 自动挂断请求失败" }
                return
            }
            var link = existingLink
            var temporary = false
            if link == nil {
                let opened = await Task.detached(priority: .utility) {
                    ADBInspector.openBridge(at: adb)
                }.value
                link = opened.link
                temporary = link != nil
            }
            defer {
                if temporary, let link {
                    Task.detached(priority: .utility) {
                        ADBInspector.closeBridge(at: adb, link: link)
                    }
                }
                self.autoHangupBusy = false
            }
            // Never send a termination request for a call which has already
            // changed on Mac, or after losing its original Android session.
            guard self.automaticAnswerAcknowledged,
                  self.livePhoneState == "OFFHOOK",
                  self.automaticAnswerSession == expectedSession,
                  self.automaticOffhookSequence == expectedSequence,
                  let link,
                  let url = URL(string: "http://127.0.0.1:\(link.localPort)/call/hangup") else {
                self.autoCallStatus = "自动挂断已取消：手机通话或连接状态已改变"
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
            request.setValue(expectedSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
            request.setValue(String(expectedSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 5
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            var result = "HANGUP_HTTP_UNAVAILABLE"
            do {
                let (body, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                if status == 200 && json?["result"] as? String == "hangup_requested" {
                    result = "HANGUP_REQUESTED"
                } else {
                    result = await Task.detached(priority: .userInitiated) {
                        ADBInspector.hangupCall(at: adb)
                    }.value
                }
            } catch {
                result = await Task.detached(priority: .userInitiated) {
                    ADBInspector.hangupCall(at: adb)
                }.value
            }
            self.log(result.contains("SUCCESS") || result == "HANGUP_REQUESTED" ||
                     result == "ENDCALL_KEY_SENT_UNCONFIRMED" ? .info : .warn,
                     .call, "手机端 Voice 自动挂断结果",
                     details: ["result": result, "trigger": reason])
            if result.contains("SUCCESS") || result == "HANGUP_REQUESTED" ||
               result == "ENDCALL_KEY_SENT_UNCONFIRMED" {
                self.autoCallStatus = "已向手机发送挂断请求，等待 Android 确认 IDLE"
                if self.liveVoiceActive || self.liveVoiceStarting {
                    self.stopLiveVoice()
                }
                self.restoreAutomaticGPTOutput(forceInput: true, userRequested: false)
                self.pollLiveBridge()
            } else {
                self.autoCallStatus = "Voice 已结束，但自动挂断未成功；请点击「挂断电话」或在手机上手动挂断"
            }
        }
    }

    // MARK: - Lightweight offline telephone reception
    func setGPTCaptureEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        gptCaptureEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_GPT_CAPTURE")
        if enabled && !localReceptionEnabled { prepareLocalReception() }
        else if !enabled && !localReceptionEnabled && !localFallbackEnabled {
            localEngineGeneration = UUID()
            localReceptionEngine?.stop(); localReceptionEngine = nil
            localReceptionReady = false; localReceptionPreparing = false
        }
    }
    func setLocalFallbackEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        localFallbackEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_LOCAL_FALLBACK")
        if enabled && !localReceptionEnabled { prepareLocalReception() }
        else if !enabled && !localReceptionEnabled && !gptCaptureEnabled {
            localEngineGeneration = UUID()
            localReceptionEngine?.stop(); localReceptionEngine = nil
            localReceptionReady = false; localReceptionPreparing = false
            localReceptionStatus = "本地备用引擎已停止"
        }
    }

    /// Only before answering the same tracked ring. Never answer a new call
    /// on the strength of an earlier call or an unprepared offline engine.
    @discardableResult
    private func tryLocalFallbackBeforeAnswer(reason: String) -> Bool {
        guard localSpeechApproved, localFallbackEnabled, !localReceptionEnabled, !localFallbackForCurrentRing,
              autoCallEnabled, localReceptionReady, localReceptionEngine?.isReady == true,
              phoneAudioTransportReady, livePhoneState == "RINGING", !answerCallBusy,
              !automaticAnswerRequested, !automaticAnswerAcknowledged,
              !liveVoiceActive, !liveVoiceStarting, !adbInstalling,
              bridgeCursor.session == observedRingingSession,
              bridgeCursor.lastSequence == observedRingingSequence,
              !bridgeCursor.session.isEmpty, bridgeCursor.lastSequence > 0,
              useShizukuWiFi || embeddedAudioProbeAvailable else { return false }
        localFallbackForCurrentRing = true
        incomingVoicePending = false; incomingVoiceDeadline = nil
        incomingPreflightPassed = false; incomingPreflightRunning = false
        incomingVoiceBlockedUntilIdle = true; voiceSessionPrepared = false
        autoStartedWebVoiceForRing = false
        embeddedVoiceBrowser.stopVoiceSessionIfActive()
        hideEmbeddedVoiceWindow()
        restoreAutomaticGPTOutput(forceInput: true)
        autoCallState.reset()
        log(.warn, .audio, "GPT 接听前未就绪，切换至已准备的本地接待", details: ["reason": reason])
        reactToLocalReception("RINGING")
        return true
    }
    func setLocalReceptionEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "OFFHOOK", livePhoneState != "RINGING" else {
            alertText = "请在电话空闲时切换语音引擎。"; return
        }
        if localReceptionEnabled == enabled { return }
        localReceptionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_LOCAL_RECEPTION")
        if enabled {
            setEmbeddedVoiceBrowserEnabled(false)
            restoreAutomaticGPTOutput(forceInput: true, userRequested: true)
            prepareLocalReception()
        } else {
            localEngineGeneration = UUID()
            localReceptionEngine?.stop(); localReceptionEngine = nil
            localReceptionReady = false; localReceptionPreparing = false
            localReceptionStatus = "本地引擎已停止"
            localCallAudioRequested = false
            localRingSession = ""; localRingSequence = 0
            manualLocalRingSession = ""; manualLocalRingSequence = 0
            localAudioAttemptedForRing = false
            setEmbeddedVoiceBrowserEnabled(true)
            if localFallbackEnabled || gptCaptureEnabled { prepareLocalReception() }
        }
    }

    func downloadLocalModel() {
        guard !localModelDownloading, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        localModelDownloading = true
        localModelStatus = "正在下载并校验模型…"
        Task { [weak self] in
            do {
                try await LocalModelStore.download()
                guard let self else { return }
                self.localModelDownloading = false
                self.localModelStatus = "模型已下载并校验，升级时保留"
                if self.localReceptionEnabled || self.localFallbackEnabled || self.gptCaptureEnabled { self.prepareLocalReception() }
            } catch {
                guard let self else { return }
                self.localModelDownloading = false
                self.localModelStatus = "模型下载或校验失败，请手动重试"
            }
        }
    }

    func prepareLocalReception() {
        guard localReceptionEnabled || localFallbackEnabled || gptCaptureEnabled else { return }
        guard !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard !localModelDownloading, LocalModelStore.filesPresent else {
            localReceptionReady = false; localReceptionPreparing = false
            localReceptionStatus = "请手动下载本地识别模型"
            if localReceptionEnabled { autoCallStatus = "本地模型未下载，暂停自动接待" }
            return
        }
        localEngineGeneration = UUID()
        let generation = localEngineGeneration
        localReceptionEngine?.stop()
        localReceptionReady = false
        localReceptionPreparing = true
        localReceptionStatus = "正在加载本地语音引擎…"
        let engine = LocalReceptionEngine(customPhrases: [.greeting: localGreeting, .goodbye: localGoodbye]) { [weak self] event in
            Task { @MainActor in
                guard let self, self.localEngineGeneration == generation,
                      self.localReceptionEnabled || self.localFallbackEnabled || self.gptCaptureEnabled else { return }
                switch event {
                case .ready:
                    self.localReceptionReady = true
                    self.localReceptionPreparing = false
                    self.localReceptionStatus = "中文识别与系统语音实际预检通过，等待来电"
                    if self.localReceptionEnabled { self.autoCallStatus = self.autoCallEnabled ? "离线接待已就绪" : "离线接待已就绪；自动接听关闭" }
                    self.log(.info, .audio, "本地接待模型与固定语音已准备", details: ["stage": "LOCAL_RECEPTION_READY"])
                case .status(let status):
                    self.localReceptionStatus = status
                case .heard(let text):
                    self.localReceptionText.append(text)
                    self.localReceptionText = Array(self.localReceptionText.suffix(16))
                    self.log(.info, .audio, "本地接待识别到一句来电者语音", details: ["stage": "LOCAL_ASR_ENDPOINT"])
                case .replyTiming(let lastAudible, let endpointToSocket):
                    var fields = ["stage": "LOCAL_REPLY_TIMING", "endpointToSocketMs": String(endpointToSocket)]
                    if let lastAudible { fields["lastAudibleToEndpointMs"] = String(lastAudible) }
                    self.log(.info, .audio, "本地回复首个可听电平帧已写入音频通道", details: fields)
                case .phrasePreparation(let milliseconds):
                    self.log(.info, .audio, "固定话术语音预生成完成",
                             details: ["stage": "LOCAL_TTS_PREPARED", "ttsPreparationMs": String(milliseconds)])
                case .failed(let code):
                    self.localReceptionReady = false
                    self.localReceptionPreparing = false
                    self.localReceptionStatus = code == "LOCAL_CHINESE_VOICE_UNAVAILABLE"
                        ? "未能生成中文系统语音。请在系统设置→辅助功能→朗读内容中安装 Tingting 中文语音，再点准备。"
                        : "本地引擎不可用：" + code
                    if code == "LOCAL_MODEL_MISSING_OR_INVALID" {
                        self.localModelStatus = "模型缺失或校验失败，请手动重新下载"
                    }
                    if self.localReceptionEnabled || self.localFallbackForCurrentRing { self.autoCallStatus = "本地引擎不可用，暂停自动接待" }
                    self.log(.warn, .audio, "本地接待引擎预检或执行失败", details: ["reason": code])
                    if (self.localReceptionEnabled || self.localFallbackForCurrentRing) && (self.liveVoiceActive || self.liveVoiceStarting) { self.stopLiveVoice() }
                }
            }
        }
        localReceptionEngine = engine
        engine.prepare()
    }

    private func localReceptionBlock(requireAutoAnswer: Bool) -> String? {
        if requireAutoAnswer && !autoCallEnabled { return "AUTO_DISABLED" }
        if !localSpeechApproved { return "SPEECH_REVIEW_REQUIRED" }
        if !localReceptionReady || localReceptionEngine?.isReady != true { return "MODEL_NOT_READY" }
        if adbInstalling { return "PHONE_BUSY" }
        if !phoneAudioTransportReady { return useShizukuWiFi ? "WIFI_AUDIO_NOT_READY" : "USB_AUDIO_NOT_READY" }
        if !useShizukuWiFi && !embeddedAudioProbeAvailable { return "HELPER_MISSING" }
        return nil
    }

    private func reportLocalReceptionBlock(_ reason: String, state: String) {
        switch reason {
        case "AUTO_DISABLED": autoCallStatus = "自动接听已关闭"
        case "SPEECH_REVIEW_REQUIRED": autoCallStatus = "请确认本地接待话术"
        case "MODEL_NOT_READY": autoCallStatus = "本地语音引擎未就绪"
        case "PHONE_BUSY": autoCallStatus = "手机安装或音频测试中，暂停接待"
        case "WIFI_AUDIO_NOT_READY": autoCallStatus = "Shizuku 音频未就绪，暂不能接待"
        case "USB_AUDIO_NOT_READY": autoCallStatus = "USB 音频未就绪，暂不能接待"
        case "HELPER_MISSING": autoCallStatus = "缺少电话音频组件"
        default: autoCallStatus = "本地接待未就绪"
        }
        let key = state + "|" + reason
        if lastLocalReceptionBlock != key {
            lastLocalReceptionBlock = key
            log(.info, .call, "本地接待暂未启动", details: ["reason": reason, "state": state])
        }
    }

    private func reactToLocalReception(_ state: String) {
        previousObservedPhoneState = state
        if state == "IDLE" {
            if localCallAudioRequested && (liveVoiceActive || liveVoiceStarting) { stopLiveVoice() }
            localCallAudioRequested = false
            automaticAnswerRequested = false; automaticAnswerAcknowledged = false
            automaticAnswerSession = ""; automaticOffhookSequence = 0
            localRingSession = ""; localRingSequence = 0
            manualLocalRingSession = ""; manualLocalRingSequence = 0
            localAudioAttemptedForRing = false
            autoCallState.reset()
            if let reason = localReceptionBlock(requireAutoAnswer: true) {
                reportLocalReceptionBlock(reason, state: state)
            } else {
                lastLocalReceptionBlock = ""
                autoCallStatus = "离线接待就绪"
            }
            return
        }
        if state == "RINGING" {
            if let reason = localReceptionBlock(requireAutoAnswer: true) {
                reportLocalReceptionBlock(reason, state: state)
                return
            }
            lastLocalReceptionBlock = ""
            guard bridgeCursor.lastSequence > 0, !bridgeCursor.session.isEmpty,
                  !answerCallBusy, !liveVoiceActive, !liveVoiceStarting,
                  !automaticAnswerRequested, !automaticAnswerAcknowledged,
                  !LocalPickupPolicy.matchesRing(session: bridgeCursor.session,
                      sequence: bridgeCursor.lastSequence, ringSession: manualLocalRingSession,
                      ringSequence: manualLocalRingSequence),
                  !(localRingSession == bridgeCursor.session && localRingSequence == bridgeCursor.lastSequence) else { return }
            localRingSession = bridgeCursor.session
            localRingSequence = bridgeCursor.lastSequence
            localAudioAttemptedForRing = false
            localReceptionText.removeAll()
            autoCallStatus = "本地引擎就绪，正在请求接听"
            answerIncomingPhoneCall(automatic: true)
            return
        }
        guard state == "OFFHOOK", !localAudioAttemptedForRing, !localCallAudioRequested,
              !liveVoiceActive, !liveVoiceStarting else { return }
        let manual = LocalPickupPolicy.matchesConnectedCall(
            session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
            ringSession: manualLocalRingSession, ringSequence: manualLocalRingSequence)
        let automatic = LocalPickupPolicy.matchesConnectedCall(
            session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
            ringSession: localRingSession, ringSequence: localRingSequence) &&
            (automaticAnswerAcknowledged || (!useShizukuWiFi && automaticAnswerRequested))
        guard manual || automatic else { return }
        if let reason = localReceptionBlock(requireAutoAnswer: !manual) {
            reportLocalReceptionBlock(reason, state: state)
            return
        }
        lastLocalReceptionBlock = ""
        if automaticAnswerAcknowledged && automaticAnswerSession == bridgeCursor.session {
            automaticOffhookSequence = bridgeCursor.lastSequence
        }
        // Explicit Mac pickup permits AI audio on this observed ring only,
        // but does not grant automatic hangup or automatic recording ownership.
        localAudioAttemptedForRing = true
        localCallAudioRequested = true
        localReceptionText.removeAll()
        autoCallStatus = "已接通，正在建立本地接待"
        log(.info, .call, "启动本地接待", details: ["mode": manual ? "MANUAL_PICKUP" : "AUTO_PICKUP"])
        startLiveVoice()
    }

    func setAutoCallEnabled(_ enabled: Bool) {
        autoCallEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_AUTO_CALL")
        if localReceptionEnabled || localFallbackForCurrentRing {
            if !enabled {
                localCallAudioRequested = false
                if liveVoiceActive || liveVoiceStarting { stopLiveVoice() }
                autoCallStatus = "本地自动接听已停止"
            } else {
                autoCallStatus = localReceptionReady ? "本地接待已就绪，等待下一通来电" : "等待本地接待引擎预检通过"
            }
            return
        }
        if !enabled {
            voiceStopCheckGeneration += 1
            automaticAnswerRequested = false
            automaticAnswerAcknowledged = false
            automaticAnswerSession = ""
            automaticOffhookSequence = 0
            autoVoiceCaptureObserved = false
            resumeAIForwardAfterVoicePause = false
            resumeAIForwardAfterIsolationRestored = false
            resumeAIForwardAfterMicrophoneRestored = false
            autoCallState.reset()
            voiceSessionPrepared = false
            incomingVoicePending = false
            incomingVoiceBlockedUntilIdle = true
            embeddedVoiceBrowser.preservePageAfterCall(reason: "IDLE")
            hideEmbeddedVoiceWindow()
            stopGPTTwoWayPhoneBridge()
            restoreAutomaticGPTOutput(forceInput: true)
            autoCallStatus = "自动接听已关闭；不会接听后续来电"
        } else {
            autoCallStatus = "自动接听已启用；请确认官方 Voice 正在运行，才能开始无人点击的来电处理"
        }
    }

    func setVoiceSessionPrepared(_ prepared: Bool) {
        if prepared && useEmbeddedVoiceBrowser &&
           ((isolatedChatGPTOutputEnabled && (!embeddedVoiceBrowser.isolatedOutputReady || !isSystemOutputSafeForIsolatedReturn())) ||
            !embeddedVoiceBrowser.microphoneActive ||
            !embeddedVoiceBrowser.isolatedMicrophoneReady ||
            !incomingPreflightPassed ||
            !(livePhoneState == "RINGING" ||
              (livePhoneState == "OFFHOOK" && (manualPickupFromTrackedRing || automaticAnswerRequested || automaticAnswerAcknowledged)))) {
            voiceSessionPrepared = false
            autoCallStatus = "等待响铃、音频预检及 WebKit 麦克风采集全部通过"
            return
        }
        if prepared { refresh() }
        voiceSessionPrepared = prepared
        if prepared {
            let problems = automaticVoiceReadinessIssues()
            if problems.isEmpty && prepareAutomaticGPTInput() {
                autoCallStatus = "已预备自动来电：下一通响铃将自动接听并建立音频（官方 Voice 会话仍需保持运行）"
            } else {
                voiceSessionPrepared = false
                autoCallStatus = problems.isEmpty
                    ? "虚拟麦克风未准备好，已暂停自动接听"
                    : "暂不能自动接听：" + problems.joined(separator: "；")
            }
        } else {
            autoCallState.reset()
            if !liveVoiceActive { restoreAutomaticGPTOutput(forceInput: true) }
            autoCallStatus = "已撤销自动接听预备状态；未结束当前通话，但不接听新来电"
        }
    }

    private func automaticVoiceReadinessIssues() -> [String] {
        var problems: [String] = []
        if !liveSyncEnabled { problems.append("请打开电话状态同步") }
        if !phoneAudioTransportReady { problems.append(useShizukuWiFi ? "Shizuku 安全 Wi-Fi 音频服务尚未就绪" : "ADB 音频通道尚未授权") }
        if !automaticGPTOutputEnabled {
            problems.append("无人值守必须开启 GPT 自动音频配置")
        }
        if !useShizukuWiFi && !embeddedAudioProbeAvailable { problems.append("缺少电话 PCM Helper") }
        if !audio.devices.contains(where: { $0.displayName.caseInsensitiveCompare("BlackHole 2ch") == .orderedSame }) {
            problems.append("缺少 BlackHole 2ch")
        }
        if !audio.devices.contains(where: { $0.displayName.caseInsensitiveCompare("BlackHole 16ch") == .orderedSame }) {
            problems.append("缺少 BlackHole 16ch")
        }
        if !AudioInspector.isUsableMonitorOutput(selectedVoiceMonitorOutputID) {
            problems.append("未找到有效的物理监听输出")
        }
        return problems
    }

    /// Route a manually picked-up, observed call only after Voice has real
    /// isolated input/output. Unlike AI-answer success this grants NO hangup
    /// capability, even if the AI voice session subsequently stops.
    private func tryStartTrackedManualPickupAudio() {
        guard manualPickupFromTrackedRing && autoCallEnabled &&
              livePhoneState == "OFFHOOK" && voiceSessionPrepared &&
              embeddedVoiceCaptureActive &&
              embeddedVoiceBrowser.isolatedMicrophoneReady &&
              (!isolatedChatGPTOutputEnabled ||
               embeddedVoiceBrowser.isolatedOutputReady) &&
              !liveVoiceStarting && !liveVoiceActive && !adbInstalling &&
              !autoCallAudioRequested &&
              manualPickupPCMStarts < 2 &&
              Date() >= manualPickupPCMRetryAfter else { return }
        manualPickupPCMStarts += 1
        manualPickupPCMRetryAfter = Date().addingTimeInterval(12)
        autoCallAudioRequested = true
        autoCallStatus = "手机已手动接通同一来电；正在自动建立电话 PCM 和 GPT 音频"
        log(.info, .audio, "手机手动接听后自动启动 GPT 电话音频",
            details: ["reason": "TRACKED_MANUAL_PICKUP_PCM"])
        startLiveVoice()
    }

    private func reactToAutomaticCallState(_ state: String) {
        // An explicit stop applies to this call only. Do not restart an
        // engine or answer again due to a delayed callback from this call.
        if state == "IDLE" { userStoppedReceptionForCall = false }
        else if userStoppedReceptionForCall { return }
        if localFallbackForCurrentRing {
            reactToLocalReception(state)
            if state == "IDLE" {
                localFallbackForCurrentRing = false
                incomingVoiceBlockedUntilIdle = false
                automaticAnswerSession = ""; automaticOffhookSequence = 0
                autoHangupAttempted = false; autoHangupBusy = false
                autoCallStatus = "本地备用接待结束，下一通优先 GPT"
            }
            return
        }
        if localReceptionEnabled { reactToLocalReception(state); return }
        let newIdle = state == "IDLE" && previousObservedPhoneState != "IDLE" &&
                      !previousObservedPhoneState.isEmpty
        previousObservedPhoneState = state
        if state == "RINGING" {
            autoHangupBusy = false
            autoHangupAttempted = false
            if !voiceSessionPrepared {
                beginOnDemandVoiceForRinging()
            }
        }
        if newIdle {
                answerCallBusy = false
            // A phone can report IDLE before the audio stream's end callback.
            // Close only sessions our app acknowledged as auto-answered;
            // a manually opened ChatGPT tab is otherwise left alone.
            if AutoCallVoiceShutdownPolicy.closeOnPhoneIdle(
                autoAnswerAcknowledged: automaticAnswerAcknowledged,
                voiceStartedForRinging: autoStartedWebVoiceForRing
            ) {
                endAutoAnsweredVoiceBrowser(reason: "PHONE_IDLED")
            }
            // Reset the auto-answer guard as soon as the Android service
            // reports IDLE. Never carry termination authority into a later call.
            voiceStopCheckGeneration += 1
            automaticAnswerRequested = false
            automaticAnswerAcknowledged = false
            automaticAnswerSession = ""
            automaticOffhookSequence = 0
            autoVoiceCaptureObserved = false
            autoHangupBusy = false
            autoHangupAttempted = false
            resumeAIForwardAfterVoicePause = false
            resumeAIForwardAfterIsolationRestored = false
            resumeAIForwardAfterMicrophoneRestored = false
            incomingVoicePending = false
            observedRingingSession = ""
            observedRingingSequence = 0
            manualPickupFromTrackedRing = false
            manualPickupPCMStarts = 0
            manualPickupPCMRetryAfter = .distantPast
            incomingPreflightRunning = false
            incomingPreflightPassed = false
            incomingVoiceBlockedUntilIdle = false
            incomingVoiceDeadline = nil
            voiceSessionPrepared = false
            autoCallState.reset()
            if useEmbeddedVoiceBrowser && embeddedVoiceBrowser.loaded {
                // The live auto-answered Voice page was already closed above.
                // Only preserve login/debug pages unrelated to auto-answer.
                embeddedVoiceBrowser.preservePageAfterCall(reason: "IDLE")
                hideEmbeddedVoiceWindow()
            }
            if liveVoiceActive || liveVoiceStarting {
                stopLiveVoice()
            } else {
                restoreAutomaticGPTOutput(forceInput: true)
            }
            // Keep only the official web page warm; no idle microphone,
            // PSTN audio or GPT reply forwarding is activated.
            if autoCallEnabled && useEmbeddedVoiceBrowser {
                embeddedVoiceBrowser.loadIfNeeded()
            }
            autoCallStatus = autoCallEnabled ? "待机 · 来电时启动 Voice" : "待机 · 自动接听已关闭"
        } else if state == "OFFHOOK" && automaticAnswerAcknowledged &&
                  bridgeCursor.session == automaticAnswerSession {
            automaticOffhookSequence = bridgeCursor.lastSequence
            if !embeddedVoiceCaptureActive && autoVoiceCaptureObserved &&
               embeddedVoiceBrowser.voiceSessionActuallyEnded {
                scheduleAutomaticHangupAfterVoiceEnds()
            }
        }
        if ManualPickupPolicy.isSameTrackedCall(
            state: state, session: bridgeCursor.session,
            sequence: bridgeCursor.lastSequence,
            ringSession: observedRingingSession,
            ringSequence: observedRingingSequence,
            automationEnabled: autoCallEnabled,
            voiceStartedForRing: autoStartedWebVoiceForRing || incomingVoicePending,
            automaticAnswerAcknowledged: automaticAnswerAcknowledged
        ) && !manualPickupFromTrackedRing {
            manualPickupFromTrackedRing = true
            autoCallStatus = "手机已手动接听，正在完成 Voice 并建立 PCM"
            log(.info, .call, "识别到当前来电由手机手动接听",
                details: ["stage": "MANUAL_PICKUP_SAME_RING"])
        }
        // Do not cancel an in-progress Voice startup just because the user
        // answered that same ring before the browser was ready.
        if state == "OFFHOOK" && incomingVoicePending && !voiceSessionPrepared &&
           !manualPickupFromTrackedRing &&
           !automaticAnswerRequested && !automaticAnswerAcknowledged {
            incomingVoicePending = false
            incomingVoiceBlockedUntilIdle = true
            incomingVoiceDeadline = nil
            autoCallStatus = "通话来源未匹配本次响铃；不会连接 GPT 电话音频"
        }
        // Fail closed if the official Voice UI was not pre-armed this session.
        // Checking for virtual devices cannot prove that ChatGPT is listening.
        let browserReady = VoiceAudioIsolationPolicy.browserReady(
            embedded: useEmbeddedVoiceBrowser,
            microphoneCapturing: embeddedVoiceCaptureActive,
            isolatedMicrophoneVerified: embeddedVoiceBrowser.isolatedMicrophoneReady,
            isolationEnabled: isolatedChatGPTOutputEnabled,
            isolatedMediaRouted: embeddedVoiceBrowser.isolatedOutputReady
        )
        let armed = autoCallEnabled && voiceSessionPrepared && browserReady &&
            automaticVoiceReadinessIssues().isEmpty && !adbInstalling &&
            (state != "OFFHOOK" || automaticAnswerAcknowledged || (!useShizukuWiFi && automaticAnswerRequested))
        let action = autoCallState.update(state: state, armed: armed)
        switch action {
        case .answerIncoming:
            // If virtual output cannot be safely established, do not answer
            // a real call with no AI voice path ready.
            guard prepareAutomaticGPTOutput() else {
                voiceSessionPrepared = false
                autoCallState.reset()
                autoCallStatus = "音频输出准备失败，已暂停自动值守并避免空接电话"
                return
            }
            autoCallStatus = "检测到响铃，音频输出已准备，正在自动请求 Android 接听……"
            log(.info, .call, "自动来电检测启动接听", details: ["state": "RINGING"])
            answerIncomingPhoneCall(automatic: true)
        case .openCallAudio:
            guard !liveVoiceStarting && !liveVoiceActive else { return }
            autoCallAudioRequested = true
            autoCallStatus = "电话已接通，自动建立双向 PCM 和 GPT 路由……"
            startLiveVoice()
        case .stopCallAudio:
            autoCallAudioRequested = false
            autoCallStatus = "电话结束，自动释放音频并恢复 Mac 输出"
            stopLiveVoice()
            restoreAutomaticGPTOutput()
        case .none:
            break
        }
        if state == "OFFHOOK" {
            tryStartTrackedManualPickupAudio()
        }
    }

    // Phone events are received from the user-authorized Android APK over ADB,
    // never from Mac Bluetooth and never from a cellular audio channel.
    private func startLiveSyncTimer() {
        guard bridgeTimer == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.bridgeTimer != nil else { return }
                self.recoverAfterMacWake()
            }
        }
        bridgeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.bridgeTimer != nil else { return }
                self.autoInspectADBIfNeeded()
                self.autoDiscoverWiFiCompanionIfNeeded()
                self.pollLiveBridge()
                self.refreshPendingBlackHoleInstall()
                self.checkEmbeddedVoiceHealth()
                self.checkIsolatedReturnSafety()
                self.drainCallWebhookIfNeeded()
                self.expirePendingFeishuRestore()
                self.maintainRecordingsIfNeeded()
                self.maintainUpdateBackupsIfNeeded()
                self.checkIdleOwnedVoiceCleanup()
            }
        }
        // Never race two independent "adb devices" launches on startup.
        // Bridge connection begins once the initial authorized-device scan
        // returns, after the Android monitor gets one bounded warm-up.
        if autoADBDetectionEnabled && !useShizukuWiFi {
            autoInspectADBIfNeeded(force: true)
        } else {
            pollLiveBridge()
        }
    }

    func setAutoADBDetectionEnabled(_ enabled: Bool) {
        autoADBDetectionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_AUTO_ADB")
        if enabled {
            nextADBScanAt = .distantPast
            autoInspectADBIfNeeded(force: true)
        }
    }

    private func checkIdleOwnedVoiceCleanup() {
        guard let deadline = idleOwnedVoiceCleanupAfter, Date() >= deadline,
              livePhoneState == "IDLE", !liveVoiceActive, !liveVoiceStarting,
              !incomingVoicePending, !incomingPreflightRunning else { return }
        idleOwnedVoiceCleanupAfter = nil
        // Only clean up a page owned by a completed automated call. Do not
        // unload manually opened login/debug windows or healthy warm pages.
        guard useEmbeddedVoiceBrowser, !embeddedVoiceWindowOpenedByUser,
              embeddedVoiceBrowser.loaded, !embeddedVoiceBrowser.voiceSessionActuallyEnded else { return }
        embeddedVoiceBrowser.releaseForIdle()
        if autoCallEnabled { embeddedVoiceBrowser.loadIfNeeded() }
        log(.warn, .audio, "通话结束后网页采集仍未释放，已重新初始化空闲网页",
            details: ["stage": "IDLE_VOICE_CAPTURE_CLEANUP"])
    }

    private func recoverAfterMacWake() {
        nextADBScanAt = .distantPast
        let stale = liveBridgeLastSync.map { Date().timeIntervalSince($0) > 20 } ?? true
        if stale && liveSyncEnabled && (liveVoiceStarting || liveVoiceActive) {
            // PCM recovery owns the existing session and bridge credentials.
            // Do not dismantle its ADB forward or reset call identity on wake.
            log(.info, .call, "Mac 唤醒时电话音频仍在运行，保留原通话连接",
                details: ["stage": "WAKE_PRESERVE_ACTIVE_CALL"])
        } else if stale && liveSyncEnabled {
            closeLiveBridge()
            resetBridgeRetry()
            livePhoneState = "未连接"
            liveBridgeStatus = "Mac 唤醒，正在自动检测并恢复来电状态……"
            log(.info, .call, "Mac 唤醒，重建可能过期的电话状态通道")
        }
        autoInspectADBIfNeeded(force: true)
        if liveSyncEnabled { pollLiveBridge() }
    }

    /// Read-only automatic discovery. Never polls or pushes audio, changes
    /// Android permissions or connects to multiple devices. Rate limits are
    /// deliberately long while live calls are streaming.
    private func autoInspectADBIfNeeded(force: Bool = false) {
        guard !useShizukuWiFi, autoADBDetectionEnabled, !adbChecking, !adbInstalling,
              !liveVoiceStarting, !liveVoiceActive,
              force || Date() >= nextADBScanAt else { return }
        adbChecking = true
        let path = selectedADBPath
        let scanGeneration = adbScanGeneration
        nextADBScanAt = Date().addingTimeInterval(bridgeLink == nil ? 2.5 : 12)
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = ADBInspector.inspect(at: path)
            let description = ADBInspector.discoveryLabel(at: path)
            await MainActor.run {
                guard let self else { return }
                guard scanGeneration == self.adbScanGeneration,
                      path == self.selectedADBPath else { return }
                self.adbChecking = false
                self.adbStatus = found.status
                self.adbDiscoveryDescription = description
                self.lastADBScanAt = Date()
                let connected = found.authorized == 1
                let hasOfflineDevice = found.offline > 0
                self.nextADBScanAt = Date().addingTimeInterval(
                    self.bridgeLink == nil ? (hasOfflineDevice ? 1.0 : 2.5) :
                    BridgeRetryPolicy.adbScanInterval(
                        authorizedDevices: found.authorized,
                        recentlySynced: self.liveBridgeLastSync.map {
                            Date().timeIntervalSince($0) <= 15
                        } ?? false))
                let signature = "\(found.installed)/\(found.authorized)/\(found.unauthorized)/\(found.offline)/\(description)"
                if signature != self.adbScanSignature {
                    self.adbScanSignature = signature
                    self.log(connected ? .info : .warn, .system,
                             "自动识别 Android ADB 状态变化",
                             details: ["installed": "\(found.installed)",
                                       "authorized": "\(found.authorized)",
                                       "unauthorized": "\(found.unauthorized)",
                                       "offline": "\(found.offline)",
                                       "source": description])
                }
                if found.offline > 0 && found.authorized == 0 {
                    self.log(.warn, .system, "检测到 Android 设备处于离线 (offline) 状态，正在执行自动重连指令……")
                    Task.detached(priority: .utility) {
                        _ = ADBInspector.reconnectOffline(at: path)
                    }
                }
                // One failed adb devices scan commonly happens while the
                // shell/PCM helper is busy. Do NOT treat a single empty scan
                // as a disconnect or tear down an existing forward.
                if connected { self.adbTransientMissingScans = 0 }
                else { self.adbTransientMissingScans += 1 }
                let stableConnected = connected ||
                    (self.adbWasAuthorized && self.adbTransientMissingScans < 3)
                self.adbWasAuthorized = stableConnected
                if stableConnected && self.liveSyncEnabled && self.bridgeLink == nil {
                    self.resetBridgeRetry()
                    self.pollLiveBridge()
                } else if !stableConnected && self.liveSyncEnabled {
                    self.liveBridgeStatus = "ADB 暂时不可用，保留已有连接并自动重试"
                }
            }
        }
    }

    func setLiveSyncEnabled(_ value: Bool) {
        liveSyncEnabled = value
        UserDefaults.standard.set(value, forKey: "SIMAI_LIVE_SYNC")
        if value {
            resetBridgeRetry()
            liveBridgeStatus = "正在连接手机"
            pollLiveBridge()
        } else {
            closeLiveBridge()
            liveBridgeStatus = "已关闭自动同步"
            livePhoneState = "未连接"
        }
    }

    /// Save locally in macOS Keychain, never in UserDefaults or diagnostics.
    /// Forwarding cannot begin until the user separately grants RECEIVE_SMS
    /// on Android. If the phone is connected, also attempt an explicit sync.
    private func drainCallWebhookIfNeeded() {
        guard localSendTranscript, !webhookDrainBusy, !appUpdating, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK",
              Date() >= nextCallWebhookDrainAt else { return }
        nextCallWebhookDrainAt = Date().addingTimeInterval(60)
        guard let settings = FeishuWebhookStore.load() else { return }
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

    private func maintainUpdateBackupsIfNeeded() {
        guard !appUpdating, !updateBackupMaintenanceBusy, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState == "IDLE", Date() >= nextUpdateBackupMaintenance else { return }
        nextUpdateBackupMaintenance = Date().addingTimeInterval(86400)
        updateBackupMaintenanceBusy = true
        Task { [weak self] in
            let moved = await Task.detached(priority: .utility) {
                UpdateBackupMaintenance.moveExpiredToTrash()
            }.value
            guard let self else { return }
            self.updateBackupMaintenanceBusy = false
            if moved > 0 { self.log(.info, .system, "旧更新备份已移入废纸篓", details: ["count": String(moved)]) }
        }
    }

    private var canChangeWebhookSettings: Bool {
        !feishuSyncBusy && !appUpdating && !adbInstalling && !webhookDrainBusy &&
        !liveVoiceActive && !liveVoiceStarting && !answerCallBusy &&
        pendingCaptureFinalizations == 0 &&
        livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
    }

    func testSavedWebhook() {
        guard canChangeWebhookSettings, let saved = FeishuWebhookStore.load(),
              let provider = saved.provider else { return }
        feishuSyncBusy = true
        feishuSyncStatus = "正在测试\(provider.label)机器人……"
        Task { [weak self] in
            let result = await LocalCallCapture.sendWebhookOnce(
                "SIM AI Assistant · Webhook 测试通知（不包含个人信息）", settings: saved)
            guard let self else { return }
            self.feishuSyncBusy = false
            switch result {
            case .confirmed:
                self.feishuSyncStatus = "\(provider.label)测试发送成功"
            case .retryable:
                self.feishuSyncStatus = "\(provider.label)测试失败，请检查网络及机器人配置"
            case .uncertain:
                self.feishuSyncStatus = "测试送达未确认，请查看机器人群；未自动重试"
            }
        }
    }

    func saveFeishuSettings() {
        guard canChangeWebhookSettings else {
            feishuSyncStatus = "接待、更新或消息处理中，请空闲后保存"
            return
        }
        let value = FeishuWebhookSettings(
            webhook: feishuWebhookDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            signingSecret: WebhookProvider.detect(feishuWebhookDraft) == .wecom ? "" : feishuSigningSecretDraft,
            enabled: feishuForwardEnabled)
        guard FeishuWebhookSettings.validWebhook(value.webhook),
              value.signingSecret.utf8.count <= 256 else {
            feishuSyncStatus = "地址格式无效：仅接受飞书或企业微信官方机器人 HTTPS Webhook"
            return
        }
        do {
            let previous = FeishuWebhookStore.load()
            try FeishuWebhookStore.save(value)
            if previous?.webhook != value.webhook || previous?.signingSecret != value.signingSecret {
                setPreauthorizedCallCapture(false)
            }
            feishuSavedOnMac = true
            feishuWebhookDraft = value.webhook
            feishuSigningSecretDraft = value.signingSecret
            feishuSyncStatus = "已安全保存到 Mac 钥匙串；正在尝试同步手机"
            log(.info, .system, "用户已在 Mac 钥匙串保存Webhook 短信设置（不记录凭证）")
            syncFeishuSettings()
        } catch {
            feishuSyncStatus = "Mac 钥匙串保存失败，请检查钥匙串访问权限"
            log(.warn, .system, "Mac 钥匙串无法保存Webhook 设置（仅错误类别）")
        }
    }

    func syncFeishuSettings() {
        guard !feishuSyncBusy, !adbInstalling, !appUpdating,
              !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else {
            feishuSyncStatus = "正在接待或安装更新，请空闲后重试同步"
            return
        }
        guard let saved = FeishuWebhookStore.load() else {
            feishuSyncStatus = "Mac 尚无已保存的 Webhook，请先保存"
            return
        }
        pendingFeishuRestore = nil
        if useShizukuWiFi {
            guard wifiDirectActive, let transport = shizukuTransport,
                  livePhoneState == "IDLE" else {
                feishuSyncStatus = "Mac 已保存；请连接已信任手机的 Shizuku Wi-Fi，空闲后同步"
                return
            }
            let generation = wifiTrustGeneration
            feishuSyncBusy = true
            feishuSyncStatus = "正在通过加密 Shizuku Wi-Fi 同步设置……"
            Task { [weak self] in
                let outcome = await transport.syncFeishuSettings(saved)
                guard let self else { return }
                self.feishuSyncBusy = false
                guard self.useShizukuWiFi, self.wifiTrustGeneration == generation else {
                    self.feishuSyncStatus = "连接信任已变化，请确认目标手机后重新同步"
                    return
                }
                switch outcome {
                case .saved(let smsPermissionGranted):
                    self.feishuSyncStatus = saved.enabled && !smsPermissionGranted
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
                    self.feishuSyncStatus = "Mac 已保存；手机未确认同步：" + guidance
                    self.log(.warn, .system, "Webhook 无线同步未确认", details: ["reason": outcome.code])
                }
            }
            return
        }
        feishuSyncBusy = true
        feishuSyncStatus = "正在检查唯一已授权手机，并通过 ADB 安全下发配置……"
        let path = selectedADBPath
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                ADBInspector.syncFeishuSettings(at: path, settings: saved)
            }.value
            guard let self else { return }
            self.feishuSyncBusy = false
            if result.succeeded {
                self.feishuSyncStatus = "配置已写入手机私有目录；打开 Companion 或收到下一条短信时自动导入。短信权限仍需手机授权。"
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
                self.feishuSyncStatus = "Mac 已保存；手机未同步：\(guidance)"
                self.log(.warn, .system, "Webhook 设置未能下发手机",
                         details: ["reason": result.code])
            }
        }
    }

    private func restoreFeishuAfterAPKInstall() {
        guard FeishuWebhookStore.load() != nil else { return }
        if !useShizukuWiFi {
            syncFeishuSettings()
        } else if wifiCredentials != nil {
            pendingFeishuRestore = (wifiTrustGeneration, Date().addingTimeInterval(120))
            feishuSyncStatus = "等待已信任手机恢复 Wi-Fi，随后同步Webhook 配置"
        } else {
            feishuSyncStatus = "Mac 已保存；请先重新建立手机信任，再手动同步Webhook 配置"
        }
    }

    private func expirePendingFeishuRestore() {
        guard let pending = pendingFeishuRestore else { return }
        if !useShizukuWiFi || pending.trustGeneration != wifiTrustGeneration || Date() >= pending.expires {
            pendingFeishuRestore = nil
            feishuSyncStatus = "未自动恢复Webhook 配置；请确认手机连接后手动同步"
        }
    }

    private func tryPendingFeishuRestore() {
        expirePendingFeishuRestore()
        guard pendingFeishuRestore != nil else { return }
        guard wifiDirectActive, livePhoneState == "IDLE", !adbInstalling,
              !appUpdating, !feishuSyncBusy, !answerCallBusy,
              !liveVoiceActive, !liveVoiceStarting else { return }
        pendingFeishuRestore = nil
        syncFeishuSettings()
    }

    func reconnectLiveBridge() {
        resetBridgeRetry()
        closeLiveBridge()
        nextADBScanAt = .distantPast
        nextBridgeForwardAttempt = .distantPast
        liveBridgeStatus = "正在重连……"
        if liveSyncEnabled { pollLiveBridge() }
    }

    private func closeLiveBridge() {
        if let link = bridgeLink {
            let selected = selectedADBPath
            Task.detached(priority: .utility) {
                ADBInspector.closeBridge(at: selected, link: link)
            }
        }
        bridgeLink = nil
        bridgeBusy = false
        bridgeUsingFileFallback = false
        nextHTTPRecoveryAttempt = .distantPast
        nextBridgeForwardAttempt = .distantPast
        bridgeGeneration += 1
        // Preserve cursor on temporary USB disconnect to avoid replaying old call events.
    }

    /// One quick, non-invasive diagnostic. Does not modify Android state or
    /// restart global ADB, and does not expose raw device identifiers.
    func inspectBridgeHealth() {
        guard !adbBridgeHealthChecking && !adbInstalling else { return }
        adbBridgeHealthChecking = true
        let adb = selectedADBPath
        let link = bridgeLink
        let generation = bridgeGeneration
        Task.detached(priority: .utility) { [weak self] in
            let report = ADBInspector.inspectBridgeHealth(at: adb, link: link)
            await MainActor.run {
                guard let self else { return }
                self.adbBridgeHealthChecking = false
                guard generation == self.bridgeGeneration else { return }
                self.adbTransportHealth = report.transport
                self.adbShellHealth = report.shell
                self.adbForwardHealth = report.forward
                self.adbBridgeHealthDetail = report.reason
                if report.code == "ADB_FORWARD_MISSING", !self.liveVoiceActive, !self.liveVoiceStarting,
                   !self.answerCallBusy, self.livePhoneState != "RINGING", self.livePhoneState != "OFFHOOK" {
                    self.closeLiveBridge()
                    self.resetBridgeRetry()
                    self.pollLiveBridge()
                }
                self.log(report.code == "PHONE_SERVICE_TIMEOUT" ? .warn : .info,
                         .call, "已检查 ADB / Shell / 状态端口健康",
                         details: ["diagnosis": report.code,
                                   "transport": report.transport,
                                   "shell": report.shell,
                                   "forward": report.forward])
            }
        }
    }

    private func resetBridgeRetry() {
        bridgeRetryAfter = .distantPast
        bridgeConsecutiveFailures = 0
    }

    /// When the Android foreground monitor is stale, request a bounded,
    /// permission-preserving wake instead of waiting for a user to reopen it.
    /// The Companion's explicit "stop listening" preference is respected.
    private func schedulePhoneMonitorWakeIfNeeded(reason: String) {
        guard ["SNAPSHOT_INVALID_OR_STALE", "SNAPSHOT_UNAVAILABLE"].contains(reason),
              liveSyncEnabled, !adbInstalling,
              Date() >= nextPhoneMonitorWakeAt else { return }
        // Repeated background FGS wake requests can be rejected by vivo.
        // Avoid hammering ADB and triggering more competing adb commands.
        nextPhoneMonitorWakeAt = Date().addingTimeInterval(25)
        let adb = selectedADBPath
        Task.detached(priority: .utility) { [weak self] in
            let code = ADBInspector.wakePhoneMonitorIfDesired(at: adb)
            await MainActor.run {
                guard let self, self.liveSyncEnabled else { return }
                let requested = ["PHONE_MONITOR_WAKE_REQUESTED",
                                 "PHONE_MONITOR_ACTIVITY_WAKE_REQUESTED"].contains(code)
                self.log(requested ? .info : .warn,
                         .call, "已检查 Android 电话监听服务自动恢复",
                         details: ["recovery": code])
                if !requested && code != "PHONE_MONITOR_USER_DISABLED" {
                    self.nextPhoneMonitorWakeAt = Date().addingTimeInterval(60)
                }
                if requested {
                    // ADB remains authorized. Prefer fresh file snapshots
                    // while the phone's HTTP listener is starting.
                    self.resetBridgeRetry()
                    self.bridgeUsingFileFallback = true
                    self.nextHTTPRecoveryAttempt = Date().addingTimeInterval(12)
                    self.pollLiveBridge()
                }
            }
        }
    }

    private func noteBridgeFailure(code: String, domain: String) {
        bridgeConsecutiveFailures += 1
        let delay: Int
        if bridgeLink == nil {
            // Fast retry while disconnected so USB plug-in or background wake reconnects quickly
            delay = 2
        } else if consecutivePollFailures < maxPollFailuresBeforeDisconnect {
            delay = 1
        } else {
            delay = min(5, Int(BridgeRetryPolicy.delay(after: bridgeConsecutiveFailures)))
        }
        bridgeRetryAfter = Date().addingTimeInterval(TimeInterval(delay))
        let isStartup = Date() < startupBridgeGraceUntil &&
            bridgeConsecutiveFailures <= 5
        liveBridgeStatus = isStartup
            ? "手机启动同步中 · 正在自动恢复电话监听（无需手动重连）"
            : (consecutivePollFailures < maxPollFailuresBeforeDisconnect
                ? "正在同步手机状态（重试中）"
                : "连接中断，将在约 \(delay) 秒后自动重试")
        // One warning per outage, then sparse checkpoints. Avoid dozens of
        // redundant JSONL entries when the phone's ADB tunnel remains unreachable.
        if bridgeConsecutiveFailures == 1 || bridgeConsecutiveFailures % 8 == 0 {
            log(isStartup ? .info : .warn, .call,
                isStartup ? "ADB 电话状态启动阶段正在重试" : "ADB 电话状态桥接连接中断",
                details: ["errorDomain": domain, "errorCode": code,
                          "retrySeconds": "\(delay)", "failures": "\(bridgeConsecutiveFailures)"])
        }
    }

    /// Existing phone-event decoder is shared by HTTP and shell-file paths,
    /// so there is exactly one state cursor across transport switches.
    private func applyBridgeSnapshot(_ snapshot: PhoneBridgeSnapshot, source: String) {
        guard snapshot.session != bridgeCursor.session || snapshot.seq >= bridgeCursor.lastSequence else { return }
        consecutivePollFailures = 0
        let priorSession = bridgeCursor.session
        let received = bridgeCursor.consume(snapshot)
        if priorSession != bridgeCursor.session {
            liveCallEvents.removeAll()
            log(.info, .call, "Android 电话状态桥接会话已建立",
                details: ["bridgeSchema": "1", "newSession": "true"])
        }
        for event in received {
            let displayTime = Date(timeIntervalSince1970: Double(event.at) / 1000)
                .formatted(date: .omitted, time: .standard)
            liveCallEvents.insert("\(displayTime) · \(event.state)", at: 0)
            liveCallEvents = Array(liveCallEvents.prefix(16))
            log(.info, .call, "收到 Android 实时电话状态",
                details: ["state": event.state, "sequence": "\(event.seq)",
                          "source": source])
        }
        if snapshot.state == "RINGING" &&
           (observedRingingSession != snapshot.session ||
            observedRingingSequence != snapshot.seq) {
            userStoppedReceptionForCall = false
            localFallbackForCurrentRing = false
            observedRingingSession = snapshot.session
            observedRingingSequence = snapshot.seq
            manualPickupFromTrackedRing = false
            manualPickupPCMStarts = 0
            manualPickupPCMRetryAfter = .distantPast
            autoCallState.reset()
            incomingVoiceBlockedUntilIdle = false
            voiceSessionPrepared = false
            incomingVoicePending = false
            incomingPreflightRunning = false
            autoStartedWebVoiceForRing = false
            automaticAnswerRequested = false
            automaticAnswerAcknowledged = false
            autoVoiceCaptureObserved = false
            autoHangupBusy = false
            autoHangupAttempted = false
            answerCallBusy = false

            // No time-based answer before the voice engine is ready.
        }
        if snapshot.state == "IDLE" &&
           received.contains(where: { $0.state == "OFFHOOK" }) {
            log(.warn, .call, "接通与挂机事件延迟到同一轮才收到，已经错过可用的电话 PCM 时间窗",
                details: ["diagnosis": "OFFHOOK_IDLED_BEFORE_POLL"])
        }
        // Track this specific OFFHOOK transition, never reuse a prior call's
        // timestamp. A phone-relative estimate avoids cross-device clock skew.
        if snapshot.state == "OFFHOOK" {
            if observedConnectionSession != snapshot.session || observedConnectionSequence != snapshot.seq {
                observedConnectionSession = snapshot.session
                observedConnectionSequence = snapshot.seq
                let receipt = ProcessInfo.processInfo.systemUptime
                observedConnectionUptime = receipt
                let event = snapshot.events.last { $0.seq == snapshot.seq && $0.state == "OFFHOOK" }
                estimatedConnectionUptime = CallRecordingTiming.estimatedConnectionUptime(
                    eventMilliseconds: event?.at, snapshotMilliseconds: snapshot.updatedAt, receiptUptime: receipt)
            }
        } else {
            observedConnectionSession = ""
            observedConnectionSequence = -1
            observedConnectionUptime = nil
            estimatedConnectionUptime = nil
        }
        livePhoneState = snapshot.state
        liveBridgeLastSync = Date()
        if let granted = snapshot.answerPermissionGranted,
           lastAndroidAnswerPermission != granted {
            lastAndroidAnswerPermission = granted
            log(granted ? .info : .warn, .call,
                granted ? "Android 已确认授予接听电话权限" : "Android 未授予接听电话权限",
                details: ["diagnosis": granted ? "ANSWER_PERMISSION_GRANTED" : "ANSWER_PERMISSION_MISSING"])
        }
        orderedAnswerReplyAvailable = snapshot.orderedAnswerReplyAvailable == true
        if let result = snapshot.privateAnswerResult,
           let transport = snapshot.lastAnswerTransport,
           let seq = snapshot.privateAnswerSequence, seq > 0 {
            let key = "\(snapshot.session)|\(seq)|\(transport)|\(result)"
            if key != lastAndroidAnswerDiagnostic {
                lastAndroidAnswerDiagnostic = key
                log(.info, .call, "Android 端接听执行阶段",
                    details: ["result": result, "transport": transport, "sequence": "\(seq)"])
            }
        }
        let realStateFresh = snapshot.realPhoneStateAt.map { stamp in
            guard let updated = snapshot.updatedAt else { return false }
            return stamp > 0 && updated >= stamp && updated - stamp < 4000
        } ?? false
        if stateMismatch.observe(session: snapshot.session, sequence: snapshot.seq, cached: snapshot.state,
                actual: snapshot.realPhoneState, fresh: realStateFresh,
                now: ProcessInfo.processInfo.systemUptime) {
            log(.warn, .call, "手机实际通话状态与缓存事件持续不一致",
                details: ["diagnosis": "TELEPHONY_CALLBACK_DELAYED",
                          "actual": snapshot.realPhoneState ?? "UNKNOWN", "cache": snapshot.state])
        }
        if let close = pendingAudioClose {
            let resolution = CallQualityDiagnostics.closeResolution(
                originalSession: close.session, originalSequence: close.sequence,
                snapshot: snapshot, elapsed: ProcessInfo.processInfo.systemUptime - close.at)
            if resolution != .pending {
                pendingAudioClose = nil
                var fields = ["stage": resolution.rawValue]
                if resolution == .normalEnd,
                   let duration = CallQualityDiagnostics.phoneConnectedDurationMs(originalSession: close.session,
                       originalSequence: close.sequence, snapshot: snapshot) {
                    fields["phoneEventConnectedMs"] = String(duration)
                    fields["streamReceivedFrames"] = String(close.rx)
                    fields["streamSentFrames"] = String(close.tx)
                    fields["phoneEventMinusReceivedPCMMs"] = String(duration - close.rx * 20)
                    fields["phoneEventMinusSentPCMMs"] = String(duration - close.tx * 20)
                    fields["timingScope"] = "PHONE_STATE_EVENT_INTERVAL_VS_STREAM_PCM_NOT_PROOF_OF_AUDIO_LOSS"
                }
                log(resolution == .stillConnected ? .warn : .info, .audio,
                    resolution == .normalEnd ? "已确认原通话正常结束" :
                    resolution == .stillConnected ? "音频已断开，但原通话仍接通" : "音频结束原因未能确认",
                    details: fields)
            }
        }
        if source == "WIFI_DIRECT" {
            wifiDirectActive = true
            isShizukuReady = snapshot.shizukuReady == true
            shizukuAudioReady = snapshot.shizukuAudioReady == true
            let readiness = String(isShizukuReady) + "|" + String(shizukuAudioReady)
            if readiness != lastWiFiReadinessLog {
                lastWiFiReadinessLog = readiness
                log(.info, .call, "无线音频就绪状态变化", details: [
                    "shizuku": String(isShizukuReady), "audio": String(shizukuAudioReady)])
            }
            if shizukuAudioReady {
                wifiPairStatus = "安全 Wi-Fi 与 Shizuku 音频已就绪"
            } else if snapshot.shizukuAudioStartupStage == "MANAGER_REQUIRED" {
                wifiPairStatus = "Shizuku 音频启动失败；打开手机 Shizuku 后返回 Companion，必要时手动重新授权"
            } else if snapshot.shizukuAudioStartupStage == "PROBE_FAILED" {
                wifiPairStatus = "Shizuku 已绑定；音频能力检测未通过，请导出诊断"
            } else {
                wifiPairStatus = "安全 Wi-Fi 已连接；等待手机 Shizuku 音频服务"
            }
        }
        reactToAutomaticCallState(snapshot.state)
        if source == "WIFI_DIRECT" { tryPendingFeishuRestore() }
        adbTransportHealth = source == "WIFI_DIRECT" ? "Shizuku Wi-Fi 模式不使用 ADB" : "ADB 已授权"
        adbShellHealth = source == "WIFI_DIRECT" ? "手机端 Shizuku" : "命令正常"
        adbForwardHealth = source == "WIFI_DIRECT" ? "TLS 局域网通道" : (source == "ADB_FILE" ? "HTTP 备用路径" : "工作正常")
        adbBridgeHealthDetail = source == "ADB_FILE"
            ? "HTTP 连接暂不可靠，已使用 ADB 私有状态快照"
            : (source == "WIFI_DIRECT" ? "Wi-Fi 局域网极速直连中" : "HTTP 状态桥接正常")
        if bridgeConsecutiveFailures > 0 {
            log(.info, .call, "电话状态同步已恢复",
                details: ["failedAttempts": "\(bridgeConsecutiveFailures)",
                          "transport": source])
        }
        resetBridgeRetry()
        startupBridgeGraceUntil = .distantPast
        if source == "WIFI_DIRECT" {
            connectionTransport = "WIFI_DIRECT"
            wifiDirectActive = true
            liveBridgeStatus = shizukuAudioReady ? "Shizuku 安全 Wi-Fi · 状态与音频就绪" : "Shizuku 安全 Wi-Fi · 音频服务等待中"
        } else if source == "ADB_HTTP" {
            connectionTransport = "ADB_HTTP"
            liveBridgeStatus = "已连接 · USB ADB HTTP 自动同步"
        } else {
            connectionTransport = "ADB_FILE"
            liveBridgeStatus = "已连接 · ADB 私有状态快照"
        }
    }

    private func pollPrivateSnapshot(generation: Int) {
        let adb = selectedADBPath
        let authorizedSerial = bridgeLink?.serial
        Task.detached(priority: .utility) { [weak self] in
            let result = ADBInspector.readPrivateStateSnapshot(
                at: adb, authorizedSerial: authorizedSerial)
            await MainActor.run {
                guard let self else { return }
                guard self.liveSyncEnabled, generation == self.bridgeGeneration else { return }
                self.bridgeBusy = false
                if let snapshot = result.snapshot {
                    self.applyBridgeSnapshot(snapshot, source: "ADB_FILE")
                    self.bridgeUsingFileFallback = true
                } else {
                    self.bridgeUsingFileFallback = true
                    if self.nextHTTPRecoveryAttempt <= Date() {
                        self.nextHTTPRecoveryAttempt = Date().addingTimeInterval(20)
                    }
                    self.consecutivePollFailures += 1
                    if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                        self.livePhoneState = "未连接"
                        self.connectionTransport = "DISCONNECTED"
                        self.wifiDirectActive = false
                        self.schedulePhoneMonitorWakeIfNeeded(reason: result.reason)
                        self.noteBridgeFailure(code: result.reason, domain: "SIMAI.ADBFile")
                    } else {
                        self.liveBridgeStatus = "已连接 · 正在同步手机状态（重试 \(self.consecutivePollFailures)/\(self.maxPollFailuresBeforeDisconnect)）"
                    }
                }
            }
        }
    }

    private func pollLiveBridge() {
        // Realtime PCM has priority over noncritical ADB status polling.
        // The Android audio helper independently detects call hang-up.
        // Resume state sync after the explicit audio preview ends.
        guard !liveVoiceStarting, !liveVoiceActive,
              liveSyncEnabled, !adbInstalling, !bridgeBusy,
              Date() >= bridgeRetryAfter else { return }
        bridgeBusy = true
        let generation = bridgeGeneration
        let since = bridgeCursor.lastSequence

        if useShizukuWiFi {
            guard let transport = shizukuTransport else {
                bridgeBusy = false
                wifiDirectActive = false; shizukuAudioReady = false
                liveBridgeStatus = wifiCredentials == nil ? "等待首次 ADB 信任（USB 或已配对的无线 ADB）" : "正在自动发现已信任的 Shizuku 手机"
                return
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let (status, data) = try await transport.request("/events?since=\(since)")
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration, self.useShizukuWiFi else { return }
                    guard status == 200 else {
                        if status == 403 {
                            self.wifiPairStatus = "手机已撤销信任；可连接已授权 USB 或无线 ADB 并重新建立信任"
                            self.log(.warn, .call, "手机拒绝无线设备认证", details: ["diagnosis": "WIFI_AUTH_REJECTED"])
                        }
                        throw URLError(.userAuthenticationRequired)
                    }
                    let snapshot = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
                    guard snapshot.schema == 1, snapshot.running, UUID(uuidString: snapshot.session) != nil,
                          ["IDLE", "RINGING", "OFFHOOK"].contains(snapshot.state),
                          snapshot.isFresh(referenceMilliseconds: Int64(Date().timeIntervalSince1970 * 1000), maxAgeMilliseconds: 20_000, maxFutureSkewMilliseconds: 5_000) else {
                        throw URLError(.badServerResponse)
                    }
                    self.applyBridgeSnapshot(snapshot, source: "WIFI_DIRECT")
                    self.bridgeBusy = false
                } catch {
                    guard generation == self.bridgeGeneration, self.useShizukuWiFi else { return }
                    self.bridgeBusy = false
                    self.consecutivePollFailures += 1
                    self.wifiDirectActive = false; self.shizukuAudioReady = false; self.isShizukuReady = false
                    let reason = (error as? WiFiControlError)?.rawValue ?? "HTTP_OR_SNAPSHOT"
                    self.liveBridgeStatus = (error as? WiFiControlError)?.errorDescription ?? "无线状态同步失败，请检查手机服务"
                    if self.consecutivePollFailures == 1 || self.consecutivePollFailures % 15 == 0 {
                        self.log(.warn, .call, "Shizuku Wi-Fi 状态连接失败", details: ["diagnosis": reason])
                    }
                    if self.consecutivePollFailures >= 3 {
                        self.connectionTransport = "DISCONNECTED"; self.livePhoneState = "未连接"
                    }
                }
            }
            return
        }

        // Use a working file snapshot without spending 2.5 seconds on a
        // known-broken HTTP forward every poll; periodically probe HTTP again.
        if bridgeUsingFileFallback, bridgeLink != nil, Date() < nextHTTPRecoveryAttempt {
            pollPrivateSnapshot(generation: generation)
        } else {
            pollLiveBridgeViaADB(generation: generation, since: since)
        }
    }

    private func pollLiveBridgeViaADB(generation: Int, since: Int) {
        if let link = bridgeLink {
            Task { [weak self] in
                guard let self else { return }
                var request = URLRequest(url: URL(
                    string: "http://127.0.0.1:\(link.localPort)/events?since=\(since)")!)
                request.httpMethod = "GET"
                request.timeoutInterval = 2.5
                request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
                request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                do {
                    let (data, response) = try await self.directBridgeSession.data(for: request)
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        throw NSError(domain: "SIMAI.ADBBridge.HTTP", code: status)
                    }
                    let snapshot = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
                    guard snapshot.schema == 1, snapshot.running,
                          ["IDLE", "RINGING", "OFFHOOK"].contains(snapshot.state),
                          snapshot.isFresh(referenceMilliseconds: Int64(Date().timeIntervalSince1970 * 1000), maxAgeMilliseconds: 20_000, maxFutureSkewMilliseconds: 5_000) else {
                        throw NSError(domain: "SIMAI.ADBBridge", code: 422)
                    }
                    self.applyBridgeSnapshot(snapshot, source: "ADB_HTTP")
                    self.bridgeUsingFileFallback = false
                    self.consecutivePollFailures = 0
                } catch {
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    let adb = self.selectedADBPath
                    let fallback = await Task.detached(priority: .utility) {
                        ADBInspector.readPrivateStateSnapshot(
                            at: adb, authorizedSerial: link.serial)
                    }.value
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    if let snapshot = fallback.snapshot {
                        self.bridgeUsingFileFallback = true
                        self.nextHTTPRecoveryAttempt = Date().addingTimeInterval(8)
                        self.applyBridgeSnapshot(snapshot, source: "ADB_FILE")
                    } else {
                        self.consecutivePollFailures += 1
                        if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                            self.livePhoneState = "未连接"
                            self.connectionTransport = "DISCONNECTED"
                            self.schedulePhoneMonitorWakeIfNeeded(reason: fallback.reason)
                            self.noteBridgeFailure(code: fallback.reason, domain: "SIMAI.ADBFile")
                            if self.bridgeConsecutiveFailures == 4 {
                                self.inspectBridgeHealth()
                            }
                            if self.bridgeConsecutiveFailures >= 5 &&
                               self.adbTransientMissingScans >= 3 &&
                               ["ADB_NOT_READY", "ADB_ENUMERATION_FAILED",
                                "ADB_ENUMERATION_TIMEOUT"].contains(fallback.reason) {
                                self.closeLiveBridge()
                            }
                        } else {
                            self.liveBridgeStatus = "已连接 · 正在同步手机状态（重试 \(self.consecutivePollFailures)/\(self.maxPollFailuresBeforeDisconnect)）"
                        }
                    }
                }
                self.bridgeBusy = false
            }
        } else {
            guard Date() >= nextBridgeForwardAttempt else {
                bridgeBusy = false
                return
            }
            nextBridgeForwardAttempt = Date().addingTimeInterval(2)
            let path = selectedADBPath
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    ADBInspector.openBridge(at: path)
                }.value
                guard let self else { return }
                guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                    if let link = result.link {
                        Task.detached(priority: .utility) {
                            ADBInspector.closeBridge(at: path, link: link)
                        }
                    }
                    return
                }
                self.bridgeBusy = false
                if let link = result.link {
                    self.bridgeLink = link
                    self.adbStatus = "ADB 已自动识别 1 台已授权手机"
                    self.adbDiscoveryDescription = ADBInspector.discoveryLabel(at: path)
                    self.adbWasAuthorized = true
                    self.liveBridgeStatus = result.message
                    if self.bridgeConsecutiveFailures == 0 {
                        self.log(.info, .call, "ADB 端口转发连接建立（未读取设备序列号）")
                    }
                    self.pollLiveBridge()
                } else {
                    if self.bridgeConsecutiveFailures == 0 { self.inspectBridgeHealth() }
                    self.consecutivePollFailures += 1
                    if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                        self.livePhoneState = "未连接"
                        self.connectionTransport = "DISCONNECTED"
                        self.noteBridgeFailure(code: "ADB_UNAVAILABLE", domain: "SIMAI.ADB")
                        self.liveBridgeStatus = "\(result.message)；自动重连已退避"
                    }
                }
            }
        }
    }

    func testWiFiConnection() {
        guard useShizukuWiFi else { wifiPingStatus = "当前使用 ADB；请选择 Shizuku Wi-Fi 模式"; return }
        guard !wifiPingTesting, let transport = shizukuTransport else {
            wifiPingStatus = "等待自动发现及首次 ADB 信任"; return
        }
        wifiPingTesting = true
        wifiPingStatus = "正在核验 TLS 证书及身份……"
        Task { [weak self] in
            guard let self else { return }
            defer { self.wifiPingTesting = false }
            do {
                let (status, _) = try await transport.request("/ping")
                self.wifiPingStatus = status == 200 ? "手机安全连接成功，正在检测 Shizuku 音频" : "手机信任已失效；请通过已授权 USB 或无线 ADB 重新建立信任"
                self.log(status == 200 ? .info : .warn, .call, "Shizuku Wi-Fi 安全连接测试", details: ["httpStatus": "\(status)"])
            } catch {
                self.wifiPingStatus = (error as? WiFiControlError)?.errorDescription ?? "无线连接失败，请检查手机服务"
                self.log(.warn, .call, "Shizuku Wi-Fi 安全连接测试失败", details: ["diagnosis": (error as? WiFiControlError)?.rawValue ?? "UNKNOWN"])
            }
            self.resetBridgeRetry(); self.pollLiveBridge()
        }
    }

    private func autoDiscoverWiFiCompanionIfNeeded() {
        guard useShizukuWiFi, liveSyncEnabled, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, !bridgeBusy, !adbInstalling,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let credentials = wifiCredentials else { importWiFiTrustIfNeeded(); return }
        guard !wifiDirectActive, Date() >= nextWiFiDiscoveryAttempt else { return }
        if let ip = WiFiDiscoveryCandidate.nextHost(trustedPin: credentials.pin, current: wifiHost,
                failed: consecutivePollFailures >= 2, candidates: wifiDiscovery.candidates) {
            nextWiFiDiscoveryAttempt = Date().addingTimeInterval(5)
            wifiHost = ip
            wifiPairStatus = "已发现信任手机，正在验证加密连接"
        }
    }

    func launchShizukuOnPhone() {
        guard !shizukuLaunching, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        shizukuLaunching = true
        shizukuStatusMessage = "正在打开官方 Shizuku……"
        let path = selectedADBPath
        let serial = useShizukuWiFi ? nil : bridgeLink?.serial
        let credentials = useShizukuWiFi ? wifiCredentials : nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let res = ADBInspector.openShizukuManager(at: path, serial: serial, trustedWiFi: credentials)
            await MainActor.run {
                guard let self else { return }
                self.shizukuLaunching = false
                self.shizukuStatusMessage = (res.success ? "✅ " : "⚠️ ") + res.message
                self.log(.info, .system, self.shizukuStatusMessage)
                self.pollLiveBridge()
            }
        }
    }

    func restartADB() {
        log(.info, .system, "正在重启 ADB 守护进程以清理冲突……")
        let path = selectedADBPath
        resetBridgeRetry()
        adbWasAuthorized = false
        adbTransientMissingScans = 0
        nextADBScanAt = .distantPast
        liveBridgeStatus = "正在重启 ADB 并重新扫描已授权设备……"
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = ADBInspector.restartADBServer(at: path)
            // Allow adb server and USB device enumeration 1.2 seconds to settle
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await MainActor.run {
                guard let self else { return }
                self.resetBridgeRetry()
                self.nextADBScanAt = .distantPast
                self.inspectADB()
            }
        }
    }

    var embeddedAudioProbeAvailable: Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(
            atPath: resources.appendingPathComponent("SIMAI-Audio-Probe.jar").path)
    }

    /// Non-invasive check may run at any time. Actual audio tests are only
    /// triggered by separate, informed consent dialogs and a connected call.
    /// Starts an independent TCP-over-ADB audio transport. No dependency on
    /// Mac's potentially stale OFFHOOK event; Android checks its real call mode.
    /// Must only be invoked following the user's explicit two-party consent.
    func startLiveVoice() {
        guard !userStoppedReceptionForCall, !liveVoiceStarting, !liveVoiceActive, !adbInstalling else { return }
        let wifiAudio = useShizukuWiFi ? shizukuTransport : nil
        if useShizukuWiFi && (wifiAudio == nil || !phoneAudioTransportReady || livePhoneState != "OFFHOOK") {
            liveVoiceStatus = "Shizuku Wi-Fi 音频服务或通话状态未就绪"; return
        }
        guard let jar = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Audio-Probe.jar"),
              useShizukuWiFi || FileManager.default.fileExists(atPath: jar.path) else {
            alertText = "未找到 Android 电话音频 Helper，请重新安装完整 Mac 包。"
            return
        }
        let localEngine = localCallAudioRequested ? localReceptionEngine : nil
        if localCallAudioRequested && (!localSpeechApproved || localEngine?.isReady != true) {
            autoCallStatus = "本地接待尚未就绪，不建立 AI 电话音频"
            return
        }
        let id = UUID().uuidString
        let audioCallSession = bridgeCursor.session
        let audioCallSequence = bridgeCursor.lastSequence
        pendingAudioClose = nil
        voiceSessionID = id
        liveVoiceStatus = "准备建立 16 kHz 双向 PCM 通道……"
        liveVoiceStarting = true
        liveVoiceActive = false
        liveVoiceMicrophoneEnabled = false
        chatGPTVoiceRouteEnabled = false
        chatGPTVoiceRouteStatus = "尚未开启（需要先建立电话音频）"
        chatGPTVoiceRouteDropped = 0
        aiReplyMonitorEnabled = false
        aiReplyToPhoneEnabled = false
        aiReplyReturnStatus = "连接电话音频后可开启 GPT 回复监听"
        aiReplyReceivedFrames = 0
        aiReplyMonitorDropped = 0
        aiReplyUplinkUnderflow = 0
        aiReplyPeakRMS = 0
        warnedSilentGPTReturn = false
        voiceRecovery = VoiceRecoveryPolicy()
        voiceRecoveryDeadline = nil
        gptTransportRecovering = false
        voiceRecoveryStartedAt = .distantPast
        recentCallerSignalAt = .distantPast
        recentReplySignalAt = .distantPast
        ranBlackHoleInputProbe = false
        gptInputRebindAttempted = false
        gptInputRebindAt = .distantPast
        blackHoleActualInputStatus = "正在等待实际电话下行 PCM"
        liveVoiceRxFrames = 0
        livePhysicalRenderFrames = 0
        liveVirtualRenderFrames = 0
        liveDownlinkPeakRMS = 0
        liveVoiceTxFrames = 0
        liveVoiceDropFrames = 0
        liveVoiceMicUnderflows = 0
        liveVoiceMicOverflows = 0
        liveVoiceUplinkLateFrames = 0
        liveVoiceMicBufferedMs = 0
        liveVoiceHandshakeAttempts = 0
        let ownedAutomaticCall = automaticAnswerAcknowledged && automaticAnswerSession == bridgeCursor.session &&
            automaticOffhookSequence > 0 && automaticOffhookSequence == bridgeCursor.lastSequence
        log(.info, .audio, "开始实时电话音频",
            details: ["mode": ownedAutomaticCall ? "AUTO_PICKUP" : "MANUAL", "mic": "muted",
                      "maxDurationSeconds": String(CallAudioSessionPolicy.maxSeconds)])
        let wantsGPTCapture = localEngine == nil && gptCaptureEnabled && autoCallAudioRequested && automaticAnswerAcknowledged && useEmbeddedVoiceBrowser
        let savedWebhook = ((localEngine != nil || wantsGPTCapture) && localSendTranscript) ? FeishuWebhookStore.load() : nil
        let validWebhook = savedWebhook.flatMap { FeishuWebhookSettings.validWebhook($0.webhook) ? $0 : nil }
        let gptEngine = wantsGPTCapture && localReceptionReady && localReceptionEngine?.isReady == true && (localRecordAudio || validWebhook != nil) ? localReceptionEngine : nil
        let capture = (localEngine != nil || gptEngine != nil) && (localRecordAudio || validWebhook != nil)
            ? LocalCallCapture(recordAudio: localRecordAudio, webhook: validWebhook, gptMode: gptEngine != nil,
                observedConnectionUptime: observedConnectionSession == bridgeCursor.session &&
                    observedConnectionSequence == bridgeCursor.lastSequence ? observedConnectionUptime : nil,
                estimatedConnectionUptime: observedConnectionSession == bridgeCursor.session &&
                    observedConnectionSequence == bridgeCursor.lastSequence ? estimatedConnectionUptime : nil) : nil
        let automaticCapture = LocalCaptureConsent.canStartAutomatically(
            configured: capture != nil && preauthorizedCallCapture,
            ownedCall: automaticAnswerAcknowledged && !automaticAnswerSession.isEmpty &&
                automaticAnswerSession == bridgeCursor.session,
            connected: livePhoneState == "OFFHOOK",
            destinationReady: !localSendTranscript || validWebhook != nil)
        callCaptureAwaitingApproval = capture != nil
        callCaptureApproved = false
        if wantsGPTCapture && gptEngine == nil && (localRecordAudio || localSendTranscript) {
            localCaptureStatus = "本地识别模型或Webhook 配置未就绪，本次 GPT 不录音 / 推送"
        }
        if capture != nil {
            localCaptureStatus = automaticCapture ? "等待自动录音 / 转写" : "等待本次录音授权"
        } else if localEngine != nil {
            localCaptureStatus = localSendTranscript && validWebhook == nil
                ? "Webhook 地址未配置；不发送文字"
                : "未开启录音或文字推送"
        }
        let stream = PhoneAudioStream(physicalMonitorOutput: UInt32(selectedVoiceMonitorOutputID),
                                      localReception: localEngine, localCapture: capture,
                                      gptCaptureEngine: gptEngine,
                                      capturePreauthorized: automaticCapture,
                                      // Ownership is established before PCM, independently
                                      // of which engine is currently speaking. A later
                                      // authorized local fallback keeps this same identity.
                                      allowOwnedLocalReconnect: (useShizukuWiFi || bridgeLink != nil) &&
                                          ownedAutomaticCall,
                                      allowOwnedGPTReconnect: localEngine == nil && (useShizukuWiFi || bridgeLink != nil) &&
                                          autoCallAudioRequested && ownedAutomaticCall &&
                                          useEmbeddedVoiceBrowser && isolatedChatGPTOutputEnabled &&
                                          embeddedVoiceBrowser.automaticVoiceButtonEnabled,
                                      silenceSeconds: silenceHangupSeconds) { [weak self] update in
            Task { @MainActor in
                guard let self, self.voiceSessionID == id else { return }
                switch update {
                case .status(let message):
                    self.liveVoiceStatus = message
                case .gptTransportInterrupted:
                    guard !self.userStoppedReceptionForCall else { break }
                    self.gptTransportRecovering = true
                    self.voiceStopCheckGeneration += 1
                    self.voiceRecoveryDeadline = nil
                    self.resumeAIForwardAfterVoicePause = false
                    self.resumeAIForwardAfterIsolationRestored = false
                    self.resumeAIForwardAfterMicrophoneRestored = false
                    self.aiReplyToPhoneEnabled = false
                    self.aiReplyMonitorEnabled = false
                    self.chatGPTVoiceRouteEnabled = false
                    self.liveVoiceMicrophoneEnabled = false
                    self.autoCallStatus = "GPT 电话音频中断，正在恢复原通话"
                    self.embeddedVoiceBrowser.stopVoiceSessionIfActive()
                case .gptTransportRecovered:
                    guard self.gptTransportRecovering, !self.userStoppedReceptionForCall else { break }
                    self.gptTransportRecovering = false
                    guard self.autoCallAudioRequested, self.automaticAnswerAcknowledged,
                          self.livePhoneState == "OFFHOOK", self.automaticAnswerSession == self.bridgeCursor.session,
                          self.automaticOffhookSequence == self.bridgeCursor.lastSequence,
                          self.useEmbeddedVoiceBrowser, self.isolatedChatGPTOutputEnabled,
                          self.embeddedVoiceBrowser.automaticVoiceButtonEnabled else {
                        self.stopLiveVoice()
                        break
                    }
                    self.voiceRecoveryStartedAt = Date()
                    self.voiceRecoveryDeadline = Date().addingTimeInterval(25)
                    self.recentReplySignalAt = .distantPast
                    self.autoCallStatus = "电话音频已恢复，重新核验 GPT Voice"
                    self.embeddedVoiceBrowser.restartVoiceForRecovery()
                case .handshakeAttempts(let count):
                    self.liveVoiceHandshakeAttempts = count
                case .active:
                    guard !self.userStoppedReceptionForCall else {
                        self.voiceStream?.stop()
                        break
                    }
                    self.liveVoiceActive = true
                    self.liveVoiceStarting = false
                    if automaticCapture, let capture, capture.isAuthorized {
                        self.callCaptureApproved = true
                        self.localCaptureStatus = "自动录音 / 转写中"
                    }
                    self.liveVoiceStatus = "实时播放电话下行中 · 麦克风默认静音"
                    if localEngine != nil {
                        self.liveVoiceStatus = "本地离线语音接待已连接 · 半双工"
                        self.autoCallStatus = "本地接待运行中 · 无 GPT、无虚拟声卡"
                        self.log(.info, .audio, "本地语音引擎已直连电话 PCM", details: ["stage": "LOCAL_PCM_ACTIVE"])
                    } else if self.autoCallAudioRequested {
                        self.enableGPTTwoWayPhoneBridge()
                        self.autoCallStatus = self.aiReplyToPhoneEnabled
                            ? "自动电话路由已开启；当前仍依赖事先启动的 ChatGPT Voice 会话"
                            : "PCM 已启动，但 GPT 回传未就绪；已保持电话上行静音，需检查音频配置"
                        if !self.aiReplyToPhoneEnabled {
                            self.log(.warn, .audio, "自动通话路由失败并保持上行静音",
                                     details: ["reason": "GPT_RETURN_NOT_READY"])
                        }
                    }
                    self.log(.info, .audio, self.useShizukuWiFi ? "Shizuku 安全 Wi-Fi 双向 PCM 通道已建立" : "ADB 双向 PCM 通道已建立",
                        details: ["sampleRate": "16000", "channels": "1", "frameMs": "20"])
                case .metrics(let received, let sent, let dropped,
                              let micUnderflows, let micOverflows,
                              let txLate, let micBufferedMs, let voiceRouteDropped,
                              let monitorRendered, let virtualRendered):
                    if self.callCaptureApproved, let capture, !capture.isAuthorized {
                        self.callCaptureApproved = false
                        self.callCaptureAwaitingApproval = false
                        self.localCaptureStatus = "本次录音与转发已停止"
                    }
                    self.liveVoiceRxFrames = received
                    self.liveVoiceTxFrames = sent
                    self.liveVoiceDropFrames = dropped
                    self.liveVoiceMicUnderflows = micUnderflows
                    self.liveVoiceMicOverflows = micOverflows
                    self.liveVoiceUplinkLateFrames = txLate
                    self.liveVoiceMicBufferedMs = micBufferedMs
                    self.chatGPTVoiceRouteDropped = voiceRouteDropped
                    self.livePhysicalRenderFrames = monitorRendered
                    self.liveVirtualRenderFrames = virtualRendered
                case .callerSilenceLimit:
                    if !self.gptTransportRecovering && self.voiceRecoveryDeadline == nil &&
                       self.automaticAnswerAcknowledged && self.livePhoneState == "OFFHOOK" {
                        self.requestAutomaticHangup(reason: "CALLER_PCM_SILENCE")
                    }
                case .downlinkSignal(let peakRMS, let recentRMS):
                    self.liveDownlinkPeakRMS = peakRMS
                    if recentRMS >= 0.012 { self.recentCallerSignalAt = Date() }
                case .replyWindowSignal(let recentRMS):
                    if recentRMS >= 0.002 { self.recentReplySignalAt = Date() }
                case .aiReturnMetrics(let captured, let monitorDropped, let uplinkUnderflow, let peakRMS):
                    self.aiReplyReceivedFrames = captured
                    self.aiReplyMonitorDropped = monitorDropped
                    self.aiReplyUplinkUnderflow = uplinkUnderflow
                    self.aiReplyPeakRMS = peakRMS
                    if !self.warnedSilentGPTReturn && captured >= 350 &&
                       peakRMS < 0.001 && self.liveDownlinkPeakRMS > 0.01 &&
                       self.chatGPTVoiceRouteEnabled {
                        self.warnedSilentGPTReturn = true
                        self.aiReplyReturnStatus =
                            "电话声音已到 BlackHole 2ch，但 GPT 回复仍完全静音；请检查 Voice 是否识别语音或是否实际输出到 BlackHole 16ch"
                        self.log(.warn, .audio, "检测到真实电话下行但 GPT 返回通道持续静音",
                            details: ["reason": "GPT_ZERO_RETURN_WITH_PHONE_AUDIO"])
                    // Verify the driver only when Voice remains silent
                    // despite sustained non-silent phone PCM. Opening a second
                    // macOS capture client on every healthy call is unnecessary.
                        // HAL output being pulled does NOT prove that BlackHole's
                        // actual input has non-silent samples. Once real phone PCM
                        // flows, make one brief independent level-only check.
                        if !self.ranBlackHoleInputProbe &&
                           self.liveVoiceRxFrames >= 350 &&
                           self.liveVirtualRenderFrames >= 200 &&
                           self.embeddedVoiceCaptureActive {
                            self.ranBlackHoleInputProbe = true
                            self.log(.info, .audio, "正在核验 BlackHole 2ch 真实输入端音量",
                                details: ["diagnosis": "BLACKHOLE2_INPUT_PROBE_STARTED"])
                            Task.detached(priority: .utility) { [weak self] in
                                let report = BlackHoleInputProbe.run(duration: 2.0)
                                await MainActor.run {
                                    guard let self, self.voiceSessionID == id else { return }
                                    self.blackHoleActualInputStatus =
                                        report.code == "BLACKHOLE2_LOOPBACK_PRESENT"
                                        ? "BlackHole 2ch 输入端确认有电话 PCM，正在核验 ChatGPT 网页"
                                        : report.code == "BLACKHOLE2_LOOPBACK_SILENT"
                                                ? "BlackHole 2ch 真实输入仍静音，请检查虚拟声卡回环"
                                                : "虚拟声卡输入检测不可用：" + report.code
                                    if report.code != "BLACKHOLE2_LOOPBACK_PRESENT", !self.gptInputRebindAttempted,
                                       self.autoCallAudioRequested, self.automaticAnswerAcknowledged,
                                       self.liveVoiceActive, self.chatGPTVoiceRouteEnabled {
                                        self.gptInputRebindAttempted = true
                                        self.gptInputRebindAt = Date()
                                        self.setChatGPTVoiceRoute(false)
                                        self.setChatGPTVoiceRoute(true)
                                        self.embeddedVoiceBrowser.checkActualMicrophoneRouting(force: true)
                                        self.log(.warn, .audio, "BlackHole 实测异常，已重建电话输入 HAL 路由", details: ["stage": "GPT_INPUT_HAL_REBOUND"])
                                    }
                                    self.log(report.code == "BLACKHOLE2_LOOPBACK_PRESENT"
                                                 ? .info : .warn, .audio,
                                        "BlackHole 2ch 实际输入端电平核验结果",
                                        details: [
                                                "diagnosis": report.code,
                                                "peakRMS": String(format: "%.5f", report.peakRMS),
                                                "sampledFrames": "\(report.sampledFrames)"
                                        ])
                                }
                            }
                        }
                    }
                case .finished(let reason, let received, let sent, let endedAt):
                    // The final event carries exact counters; periodic UI
                    // metrics can still be queued on the main actor.
                    self.liveVoiceRxFrames = received
                    self.liveVoiceTxFrames = sent
                    if reason == "AUDIO_REMOTE_CLOSED", !audioCallSession.isEmpty, audioCallSequence > 0 {
                        self.pendingAudioClose = (audioCallSession, audioCallSequence, endedAt, received, sent)
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: 8_000_000_000)
                            guard let self, let close = self.pendingAudioClose,
                                  close.at == endedAt, close.session == audioCallSession,
                                  close.sequence == audioCallSequence else { return }
                            self.pendingAudioClose = nil
                            self.log(.info, .audio, "音频结束后未及时获得通话状态确认",
                                     details: ["stage": "AUDIO_END_UNVERIFIED"])
                        }
                    }
                    self.gptTransportRecovering = false
                    self.callCaptureAwaitingApproval = false
                    self.callCaptureApproved = false
                    self.voiceRecoveryDeadline = nil
                    // The Android PCM helper independently watches the real
                    // cellular AudioManager call mode. In the 21:53 report it
                    // closed while the Companion snapshot still said OFFHOOK;
                    // waiting only for IDLE leaves WebKit recording forever.
                    // Fail closed on a terminated auto-answered PCM stream,
                    // without attempting to hang up an uncertain phone call.
                    let closeAutoVoice = localEngine == nil && AutoCallVoiceShutdownPolicy.closeOnAudioEnd(
                        reason: reason,
                        automaticAudioSession: self.autoCallAudioRequested
                    )
                    if localEngine != nil || self.localFallbackForCurrentRing {
                        self.localCallAudioRequested = false
                        self.autoCallStatus = "本地语音通道已结束：" + reason
                    }
                    if let capture {
                            self.pendingCaptureFinalizations += 1
                            self.localCaptureStatus = "正在完成本地存档 / 文字推送"
                            Task { [weak self] in
                                let result = await capture.finish(reason: reason, receivedFrames: received, sentFrames: sent, endedAt: endedAt)
                                guard let self else { return }
                                self.pendingCaptureFinalizations = max(0, self.pendingCaptureFinalizations - 1)
                                if self.voiceSessionID == id { self.localCaptureStatus = result.status }
                                self.log(.info, .audio, "本地接待存档与推送流程结束", details: ["stage": "LOCAL_CAPTURE_FINISHED", "result": result.status])
                                if !result.metrics.isEmpty {
                                    var fields = result.metrics
                                    fields["stage"] = "CALL_RECORDING_QUALITY"
                                    self.log(.info, .audio, "匿名录音完整性统计", details: fields)
                                }
                            }
                    }
                    if CallAudioSessionPolicy.isLimitReason(reason) &&
                       self.automaticAnswerAcknowledged &&
                       self.livePhoneState == "OFFHOOK" {
                        // The phone must not stay connected without its PCM
                        // audio path when the Android helper reaches its cap.
                        self.requestAutomaticHangup(reason: "PCM_SESSION_LIMIT")
                    }
                    if self.autoCallAudioRequested {
                        self.autoCallStatus = "自动电话音频已停止：" + reason
                        self.autoCallAudioRequested = false
                    }
                    self.liveVoiceStarting = false
                    self.liveVoiceActive = false
                    self.liveVoiceMicrophoneEnabled = false
                    self.chatGPTVoiceRouteEnabled = false
                    self.chatGPTVoiceRouteStatus = "电话已结束，虚拟麦克风已停止"
                    self.aiReplyMonitorEnabled = false
                    self.aiReplyToPhoneEnabled = false
                    self.aiReplyReturnStatus = "电话音频已结束，GPT 回复路由已释放"
                    self.liveVoiceStatus = "实时语音已停止（\(reason)）"
                    self.voiceStream = nil
                    // The Android helper also enforces a bounded session timeout,
                    // so restore global sound output even without an IDLE event.
                    self.restoreAutomaticGPTOutput()
                    // Resume anonymous call-state synchronization without
                    // rebuilding the ADB connection unnecessarily.
                    self.pollLiveBridge()
                    if localEngine == nil && self.liveVoiceRxFrames > 100 &&
                       self.liveVirtualRenderFrames == 0 {
                        self.log(.warn, .audio, "BlackHole 虚拟麦克风音频引擎未实际渲染任何 PCM",
                                 details: ["reason": "BLACKHOLE_RENDER_STALLED"])
                    }
                    if self.liveVoiceRxFrames > 100 && self.liveDownlinkPeakRMS < 0.001 {
                        self.log(.warn, .audio, "电话 PCM 已接收但未检测到明显的人声电平",
                                 details: ["reason": "PHONE_DOWNLINK_POSSIBLY_SILENT"])
                    }
                    if self.aiReplyReceivedFrames > 100 && self.aiReplyPeakRMS < 0.001 {
                        self.log(.warn, .audio, "GPT 回复采集帧存在但未检测到明显输出声音",
                                 details: ["reason": "GPT_OUTPUT_SILENT_OR_NOT_ROUTED"])
                    }
                    self.log(["USER_STOPPED", "AUDIO_REMOTE_CLOSED"].contains(reason) ? .info : .warn, .audio,
                        "实时电话音频会话结束", details: [
                            "reason": reason, "rxFrames": "\(self.liveVoiceRxFrames)",
                            "phoneDownlinkPeakRMS": String(format: "%.5f", self.liveDownlinkPeakRMS),
                            "txFrames": "\(self.liveVoiceTxFrames)",
                            "dropped": "\(self.liveVoiceDropFrames)",
                            "micUnderflows": "\(self.liveVoiceMicUnderflows)",
                            "micOverflows": "\(self.liveVoiceMicOverflows)",
                            "uplinkLateFrames": "\(self.liveVoiceUplinkLateFrames)",
                            "micBufferedMs": "\(self.liveVoiceMicBufferedMs)",
                            "voiceRouteDropped": "\(self.chatGPTVoiceRouteDropped)",
                            "physicalRenderedFrames": "\(self.livePhysicalRenderFrames)",
                            "virtualMicRenderedFrames": "\(self.liveVirtualRenderFrames)",
                            "aiReturnCaptured": "\(self.aiReplyReceivedFrames)",
                            "aiReturnMonitorDropped": "\(self.aiReplyMonitorDropped)",
                            "aiReturnUplinkUnderflow": "\(self.aiReplyUplinkUnderflow)",
                            "aiReturnPeakRMS": String(format: "%.5f", self.aiReplyPeakRMS),
                            "handshakeAttempts": "\(self.liveVoiceHandshakeAttempts)"])
                    // Release media after the PCM stream/queues are torn
                    // down, avoiding reentrant WebKit microphone callbacks
                    // that would try to stop an already-closing audio stream.
                    if closeAutoVoice {
                        self.endAutoAnsweredVoiceBrowser(
                            reason: "AUTO_CALL_PCM_REMOTE_CLOSED")
                        self.autoCallStatus =
                            "手机通话音频已断开，已停止 GPT Voice 并保持页面就绪"
                    }
                }
            }
        }
        voiceStream = stream
        stream.start(adb: selectedADBPath, jar: jar, wifi: wifiAudio, usbLink: useShizukuWiFi ? nil : bridgeLink, callSession: bridgeCursor.session, callSequence: bridgeCursor.lastSequence)
    }

    /// Local, opt-in PCM routing to BlackHole 2ch, without any ChatGPT API.
    /// ChatGPT output remains on Mac; no automated voice replies to caller.
    func setChatGPTVoiceRoute(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream else { return }
        do {
            try voiceStream.setChatGPTInputRouting(enabled)
            chatGPTVoiceRouteEnabled = enabled
            chatGPTVoiceRouteStatus = enabled
                ? "电话下行已输出至 BlackHole 2ch；请在 ChatGPT Voice 中选择此麦克风"
                : "已断开 BlackHole 虚拟麦克风"
            log(.info, .audio, enabled
                ? "用户主动将电话下行送入 ChatGPT 虚拟麦克风"
                : "用户主动断开 ChatGPT 虚拟麦克风",
                details: ["route": enabled ? "PHONE_TO_BLACKHOLE" : "OFF"])
        } catch {
            chatGPTVoiceRouteEnabled = false
            chatGPTVoiceRouteStatus = "路由失败：请检查 BlackHole 2ch 安装及音频设备权限"
            log(.warn, .audio, "ChatGPT 虚拟麦克风路由初始化失败",
                details: ["route": "PHONE_TO_BLACKHOLE", "status": "ROUTE_UNAVAILABLE"])
        }
    }

    /// ChatGPT must output to BlackHole 16ch. Mac speakers/headphones are
    /// chosen separately and never replaced by a virtual device.
    func setAIReplyMonitor(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream else { return }
        if enabled {
            guard prepareAutomaticGPTOutput() else {
                aiReplyReturnStatus = "无法自动切换 BlackHole 16ch，未开启监听"
                return
            }
            guard let physicalID = UInt32(selectedVoiceMonitorOutputID) else {
                restoreAutomaticGPTOutput()
                aiReplyReturnStatus = "请先选择真实耳机/扬声器作为监听设备"
                return
            }
            do {
                try voiceStream.setAIReplyMonitoring(true, physicalOutputID: physicalID)
                aiReplyMonitorEnabled = true
                aiReplyToPhoneEnabled = false
                voiceStream.setCallerMonitorEnabled(allowCallerMonitorDuringAI)
                aiReplyReturnStatus = allowCallerMonitorDuringAI
                    ? "正在同时监听电话与 GPT，若听到回音可关闭双路监听"
                    : "本地防回音：只监听 GPT 回复；电话对方仍正常送入 GPT"
                log(.info, .audio, "用户主动开启独立 GPT 回复监听",
                    details: ["route": "BLACKHOLE16_TO_PHYSICAL", "phoneForward": "off",
                              "callerMonitor": allowCallerMonitorDuringAI ? "ON" : "OFF"])
            } catch {
                aiReplyMonitorEnabled = false
                aiReplyToPhoneEnabled = false
                voiceStream.setCallerMonitorEnabled(true)
                restoreAutomaticGPTOutput()
                aiReplyReturnStatus = "监听启动失败，请核对 BlackHole 16ch 和输出设备；失败细节请导出诊断"
                let ns = error as NSError
                // LiveAudioFailure only contains predefined internal reason codes,
                // not device names, paths, secrets, or captured audio.
                let reason = String(describing: error)
                log(.warn, .audio, "GPT 回复监听初始化失败",
                    details: ["category": "AI_RETURN_MONITOR", "errorDomain": ns.domain,
                              "errorCode": "\(ns.code)",
                              "failure": reason.prefix(80).description])
            }
        } else {
            do { try voiceStream.setAIReplyMonitoring(false) } catch {}
            aiReplyMonitorEnabled = false
            aiReplyToPhoneEnabled = false
            voiceStream.setCallerMonitorEnabled(true)
            restoreAutomaticGPTOutput()
            aiReplyReturnStatus = "已关闭 GPT 回复监听及电话回传"
            log(.info, .audio, "用户关闭 GPT 回复监听与电话回传",
                details: ["route": "AI_RETURN_OFF"])
        }
    }

    /// Second distinct opt-in required before any captured AI audio can
    /// enter the PSTN. Disabling restores silence rather than re-enabling mic.
    func setAIReplyToPhone(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream,
              !enabled || (!gptTransportRecovering && !userStoppedReceptionForCall) else { return }
        if !enabled {
            resumeAIForwardAfterIsolationRestored = false
            resumeAIForwardAfterMicrophoneRestored = false
            resumeAIForwardAfterVoicePause = false
        }
        if enabled && useEmbeddedVoiceBrowser && isolatedChatGPTOutputEnabled &&
           !VoiceAudioIsolationPolicy.canForwardIsolated(
                physicalDefaultOutput: isSystemOutputSafeForIsolatedReturn(),
                microphoneCapturing: embeddedVoiceBrowser.microphoneActive,
                microphoneVerified: embeddedVoiceBrowser.isolatedMicrophoneReady,
                mediaRouted: embeddedVoiceBrowser.isolatedOutputReady) {
            try? voiceStream.setAIReplyToPhone(false)
            aiReplyToPhoneEnabled = false
            aiReplyReturnStatus = "独立输出尚未核验，保持电话回传静音"
            return
        }
        do {
            try voiceStream.setAIReplyToPhone(enabled)
            aiReplyToPhoneEnabled = enabled
            if enabled {
                liveVoiceMicrophoneEnabled = false
            }
            aiReplyReturnStatus = enabled
                ? "GPT 回复已人工授权发送到电话；Mac 麦克风已静音，可立即关闭回传"
                : "GPT 回复仅供 Mac 耳机监听，电话回传关闭"
            log(.info, .audio, enabled
                ? "用户主动授权 GPT 音频回传运营商电话"
                : "用户立即关闭 GPT 音频回传运营商电话",
                details: ["phoneForward": enabled ? "on" : "off"])
        } catch {
            aiReplyToPhoneEnabled = false
            aiReplyReturnStatus = "GPT 电话回传未启动，请先开启监听并确认音频路由"
            log(.warn, .audio, "GPT 电话回传未启动",
                details: ["category": "AI_RETURN_TO_PHONE"])
        }
    }

    /// Explicit confirmation in UI is required every session. This does not
    /// create/start a ChatGPT Voice conversation, bypass its microphone prompt
    /// or automatically answer calls. User first verifies the official Voice
    /// session is open with BlackHole 2ch input / 16ch output.
    func enableGPTTwoWayPhoneBridge() {
        guard !localFallbackForCurrentRing, !gptTransportRecovering, !userStoppedReceptionForCall else { return }
        guard liveVoiceActive, voiceStream != nil else {
            aiReplyReturnStatus = "请先接听真实电话，并建立实时通话音频"
            return
        }
        guard !aiReplyToPhoneEnabled else { return }
        guard prepareAutomaticGPTOutput() else {
            aiReplyReturnStatus = "无法自动配置 BlackHole 16ch，已保持电话回传关闭"
            return
        }
        setChatGPTVoiceRoute(true)
        guard chatGPTVoiceRouteEnabled else {
            restoreAutomaticGPTOutput()
            aiReplyReturnStatus = "GPT 双向桥接未启动：电话→BlackHole 2ch 路由失败"
            return
        }
        setAIReplyMonitor(true)
        guard aiReplyMonitorEnabled else {
            setChatGPTVoiceRoute(false)
            restoreAutomaticGPTOutput()
            aiReplyReturnStatus = "GPT 双向桥接未启动：BlackHole 16ch 或物理耳机监听不可用"
            return
        }
        setAIReplyToPhone(true)
        guard aiReplyToPhoneEnabled else {
            setAIReplyMonitor(false)
            setChatGPTVoiceRoute(false)
            restoreAutomaticGPTOutput()
            aiReplyReturnStatus = "GPT 双向桥接未启动：已恢复全部关闭状态"
            return
        }
        aiReplyReturnStatus = "GPT 双向电话桥接已人工开启；正在转发 Voice 输出，可随时一键停止"
        log(.info, .audio, "用户确认开启双向 GPT 电话语音路由",
            details: ["mode": "MANUAL_CONSENT_GATED_BRIDGE"])
    }

    /// Explicit dashboard stop: halt this reception without hanging up
    /// the cellular call or changing the next-call automation preference.
    func stopReceptionForCurrentCall() {
        guard liveVoiceActive || liveVoiceStarting else { return }
        userStoppedReceptionForCall = true
        voiceStopCheckGeneration += 1
        incomingVoicePending = false
        incomingVoiceDeadline = nil
        incomingPreflightPassed = false
        incomingVoiceBlockedUntilIdle = true
        voiceSessionPrepared = false
        let closeOwnedBrowser = autoStartedWebVoiceForRing || autoCallAudioRequested
        autoCallAudioRequested = false
        automaticAnswerRequested = false
        automaticAnswerAcknowledged = false
        autoVoiceCaptureObserved = false
        automaticAnswerSession = ""
        automaticOffhookSequence = 0
        autoCallState.reset()
        stopGPTTwoWayPhoneBridge()
        stopLiveVoice()
        if closeOwnedBrowser && useEmbeddedVoiceBrowser {
            embeddedVoiceBrowser.preservePageAfterCall(reason: "USER_STOPPED_RECEPTION")
            hideEmbeddedVoiceWindow(force: true)
            embeddedVoiceBrowser.stopVoiceSessionIfActive()
            idleOwnedVoiceCleanupAfter = Date().addingTimeInterval(8)
        }
        restoreAutomaticGPTOutput(forceInput: true)
        autoCallStatus = "已停止本次接待；下一通按原设置处理"
        log(.info, .call, "用户停止本次接待，取消本次自动恢复与自动挂机资格",
            details: ["stage": "USER_STOP_RECEPTION"])
    }

    func stopGPTTwoWayPhoneBridge() {
        let interrupted = gptTransportRecovering
        gptTransportRecovering = false
        voiceRecoveryDeadline = nil
        voiceRecovery = VoiceRecoveryPolicy()
        autoCallAudioRequested = false
        resumeAIForwardAfterIsolationRestored = false
        resumeAIForwardAfterMicrophoneRestored = false
        resumeAIForwardAfterVoicePause = false
        if interrupted || ((localReceptionEnabled || localFallbackForCurrentRing) && (liveVoiceActive || liveVoiceStarting)) {
            stopLiveVoice()
            return
        }
        if aiReplyToPhoneEnabled { setAIReplyToPhone(false) }
        if aiReplyMonitorEnabled { setAIReplyMonitor(false) }
        if chatGPTVoiceRouteEnabled { setChatGPTVoiceRoute(false) }
        restoreAutomaticGPTOutput()
        aiReplyReturnStatus = "GPT 双向电话桥接已全部停止，电话上行恢复静音"
        log(.info, .audio, "用户立即停止双向 GPT 电话音频",
            details: ["mode": "ALL_GPT_ROUTES_OFF"])
    }

    func stopLiveVoice() {
        gptTransportRecovering = false
        voiceRecoveryDeadline = nil
        resumeAIForwardAfterIsolationRestored = false
        resumeAIForwardAfterMicrophoneRestored = false
        resumeAIForwardAfterVoicePause = false
        if (localReceptionEnabled || localFallbackForCurrentRing) && (livePhoneState == "RINGING" || livePhoneState == "OFFHOOK") {
            localAudioAttemptedForRing = true
        }
        guard liveVoiceStarting || liveVoiceActive else {
            restoreAutomaticGPTOutput()
            return
        }
        liveVoiceMicrophoneEnabled = false
        chatGPTVoiceRouteEnabled = false
        aiReplyMonitorEnabled = false
        aiReplyToPhoneEnabled = false
        liveVoiceStatus = "正在停止并释放电话音频通道……"
        voiceStream?.stop()
        restoreAutomaticGPTOutput()
    }

    func setLiveVoiceMicrophone(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream else { return }
        guard enabled else {
            do { try voiceStream.setMicrophone(false) } catch { }
            liveVoiceMicrophoneEnabled = false
            liveVoiceStatus = "电话下行实时播放中 · Mac 麦克风已静音"
            log(.info, .audio, "用户关闭 Mac 电话上行麦克风")
            return
        }

        func enable() {
            guard self.liveVoiceActive, let voiceStream = self.voiceStream else { return }
            do {
                try voiceStream.setMicrophone(true)
                self.liveVoiceMicrophoneEnabled = true
                self.liveVoiceStatus = "双向实时语音已开启（建议佩戴耳机防止回声）"
                self.log(.info, .audio, "用户主动开启 Mac 实时通话麦克风")
            } catch {
                self.liveVoiceMicrophoneEnabled = false
                self.liveVoiceStatus = "Mac 麦克风启动失败，请检查输入设备及权限"
                let err = error as NSError
                self.log(.warn, .audio, "实时通话麦克风无法启动",
                    details: ["errorDomain": err.domain, "errorCode": "\(err.code)"])
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: enable()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted { self.setLiveVoiceMicrophone(true) }
                    else { self.handleMicDenied() }
                }
            }
        default: handleMicDenied()
        }
    }

    /// Require same Android ring before acknowledging a private-file request.
    private func recordPrivateAutomaticAnswer(expectedSession: String, expectedSequence: Int, viaWiFi: Bool = false) -> Bool {
        guard bridgeCursor.session == expectedSession,
              (livePhoneState == "RINGING" && bridgeCursor.lastSequence == expectedSequence) ||
              (livePhoneState == "OFFHOOK" && bridgeCursor.lastSequence == expectedSequence + 1)
              else { return false }
        automaticAnswerRequested = true
        automaticAnswerAcknowledged = true
        automaticAnswerSession = expectedSession
        autoCallState.markAnswerAttempted()
        autoVoiceCaptureObserved = autoVoiceCaptureObserved || embeddedVoiceCaptureActive
        answerCallStatus = viaWiFi ? "Shizuku 接听请求已确认" : "Android 已通过独立私有通道请求接听；正在确认 OFFHOOK"
        log(.info, .call, viaWiFi ? "Shizuku 安全 Wi-Fi 接听请求成功" : "Android 独立私有通道接听请求成功",
            details: ["result": viaWiFi ? "SHIZUKU_ANSWER_REQUESTED" : "ANSWER_FALLBACK_REQUESTED"])
        if livePhoneState == "OFFHOOK" {
            automaticOffhookSequence = bridgeCursor.lastSequence
            reactToAutomaticCallState("OFFHOOK")
        }
        return true
    }

    /// User-authorized phone-answer request (manually or automatically). The Android
    /// Companion re-checks its own call state, refuses all non-ringing calls,
    /// and requires separate ANSWER_PHONE_CALLS permission.
    func answerIncomingPhoneCall(automatic: Bool = false) {
        guard !answerCallBusy && !adbInstalling, livePhoneState == "RINGING",
              !bridgeCursor.session.isEmpty, bridgeCursor.lastSequence > 0 else { return }
        if automatic {
            let engineReady = (localReceptionEnabled || localFallbackForCurrentRing)
                ? (localSpeechApproved && localReceptionReady && localReceptionEngine?.isReady == true &&
                   localRingSession == bridgeCursor.session && localRingSequence == bridgeCursor.lastSequence)
                : (voiceSessionPrepared && incomingPreflightPassed && useEmbeddedVoiceBrowser &&
                   embeddedVoiceBrowser.microphoneActive && embeddedVoiceBrowser.isolatedMicrophoneReady &&
                   (!isolatedChatGPTOutputEnabled || (embeddedVoiceBrowser.isolatedOutputReady && isSystemOutputSafeForIsolatedReturn())))
            guard engineReady, phoneAudioTransportReady else {
                autoCallStatus = "语音引擎或所选电话音频通道未就绪，不自动接听"
                return
            }
            automaticAnswerRequested = true
            automaticAnswerAcknowledged = false
            // Preserve the ring's session ownership through HTTP failure,
            // so a later IDLE always closes Voice and releases the mic.
            automaticAnswerSession = ""
            automaticOffhookSequence = 0
            autoVoiceCaptureObserved = embeddedVoiceCaptureActive
            autoHangupAttempted = false
            autoCallState.markAnswerAttempted()
        }
        answerCallBusy = true
        answerCallStatus = "正在接听…"
        log(.info, .call, "已请求接听电话", details: ["mode": automatic ? "AUTO" : "MANUAL", "transport": useShizukuWiFi ? "WIFI" : "USB"])
        let expectedRingSession = bridgeCursor.session
        let expectedRingSequence = bridgeCursor.lastSequence
        if !automatic && (localReceptionEnabled || localFallbackForCurrentRing) {
            manualLocalRingSession = expectedRingSession
            manualLocalRingSequence = expectedRingSequence
            localAudioAttemptedForRing = false
        }
        let existingLink = bridgeLink
        let path = selectedADBPath
        Task { [weak self] in
            guard let self else { return }

            if self.useShizukuWiFi {
                defer { self.answerCallBusy = false }
                guard let transport = self.shizukuTransport,
                      self.bridgeCursor.session == expectedRingSession,
                      self.bridgeCursor.lastSequence == expectedRingSequence,
                      self.livePhoneState == "RINGING" else {
                    self.answerCallStatus = "来电已变化或无线连接不可用"
                    return
                }
                do {
                    let (http, body) = try await transport.request("/call/answer", method: "POST", session: expectedRingSession, sequence: expectedRingSequence, manualAnswer: !automatic)
                    let parsed = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                    if http == 200 && parsed?["result"] as? String == "answer_requested" {
                        if automatic { _ = self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession, expectedSequence: expectedRingSequence, viaWiFi: true) }
                        self.answerCallStatus = "Shizuku 接听请求成功，等待 OFFHOOK"
                        self.log(.info, .call, "已通过安全 Wi-Fi 请求接听", details: ["result": "SHIZUKU_ANSWER_REQUESTED"])
                    } else {
                        if automatic { self.automaticAnswerRequested = http == 202 }
                        let raw = parsed?["error"] as? String ?? ""
                        let known = ["shizuku_audio_not_ready", "PERMISSION_REQUIRED", "RING_CHANGED", "RING_EXPIRED", "ANSWER_IN_PROGRESS", "ANSWER_UNAVAILABLE", "SHIZUKU_ANSWER_FAILED", "forbidden", "missing_call_guard"]
                        let reason = known.contains(raw) ? raw : "UNKNOWN"
                        switch reason {
                        case "shizuku_audio_not_ready": self.answerCallStatus = "音频未就绪，暂不自动接听"
                        case "PERMISSION_REQUIRED": self.answerCallStatus = "手机缺少接听权限"
                        case "RING_CHANGED", "RING_EXPIRED": self.answerCallStatus = "来电已变化或超时"
                        case "ANSWER_IN_PROGRESS": self.answerCallStatus = "手机正在接听"
                        default: self.answerCallStatus = "接听未确认（HTTP \(http)）"
                        }
                        self.log(.warn, .call, "无线接听未确认", details: ["httpStatus": "\(http)", "reason": reason])
                    }
                } catch {
                    if automatic { self.automaticAnswerRequested = false }
                    self.answerCallStatus = "无线接听请求失败"
                    self.log(.warn, .call, "无线接听请求失败", details: ["diagnosis": (error as? WiFiControlError)?.rawValue ?? "UNKNOWN"])
                }
                return
            }

            // On the new Companion or when status uses ADB_FILE (e.g. during vivo ringing),
            // use the local guarded shell answer directly to avoid a 3s+ HTTP timeout.
            if automatic, self.bridgeUsingFileFallback,
               let existingLink {
                self.log(.info, .call, "HTTP 状态不稳定，优先使用本地受控 Shell 接听",
                         details: ["diagnosis": "ANSWER_ORDERED_BROADCAST_FIRST"])
                let result = await Task.detached(priority: .userInitiated) {
                    ADBInspector.answerRingingViaPrivateLocalShell(
                        at: path, expectedSession: expectedRingSession,
                        expectedSequence: expectedRingSequence, expectedSerial: existingLink.serial)
                }.value
                self.log(.info, .call, "手机端广播接听回执", details: ["result": result])
                if result == "ANSWER_FALLBACK_REQUESTED" {
                    _ = self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession,
                        expectedSequence: expectedRingSequence)
                    self.answerCallBusy = false
                    return
                }
                if ["ANSWER_FALLBACK_PERMISSION_REQUIRED", "ANSWER_FALLBACK_RING_CHANGED",
                    "ANSWER_FALLBACK_WORKER_INACTIVE", "ANSWER_FALLBACK_IN_PROGRESS"].contains(result) {
                    self.automaticAnswerRequested = result == "ANSWER_FALLBACK_IN_PROGRESS"
                    self.answerCallBusy = false
                    self.answerCallStatus = "手机接听状态：" + result
                    return
                }
            }
            // Regression correction from the verified v0.4.21 path: never
            // reuse a potentially stale/blocked polling TCP forward to answer
            // a cellular call. Create a distinct authenticated ADB forward.
            let dedicated = await Task.detached(priority: .userInitiated) {
                ADBInspector.openBridge(at: path)
            }.value.link
            let temporaryLink = dedicated
            guard let link = dedicated ?? existingLink else {
                if automatic { self.automaticAnswerRequested = false }
                self.answerCallBusy = false
                self.answerCallStatus = "无法连接手机电话监听服务；请确认 Companion 已启动且只有一台已授权手机"
                self.log(.warn, .system, "手动接听未建立手机桥接",
                         details: ["reason": "MANUAL_ANSWER_BRIDGE_UNAVAILABLE"])
                return
            }
            self.log(.info, .call, "已选择接听专用 ADB 转发通道",
                     details: ["diagnosis": dedicated == nil
                        ? "ANSWER_SHARED_BRIDGE_ONLY" : "ANSWER_DEDICATED_BRIDGE"])
            defer {
                // Shared status polling keeps its separate forward. This
                // temporary answer-only forward is always removed after use.
                if let disposable = temporaryLink {
                    Task.detached(priority: .utility) {
                        ADBInspector.closeBridge(at: path, link: disposable)
                    }
                }
                self.answerCallBusy = false
            }
            guard let url = URL(string: "http://127.0.0.1:\(link.localPort)/call/answer") else {
                self.answerCallStatus = "本地接听请求地址无效"
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 3
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            request.setValue(expectedRingSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
            request.setValue(String(expectedRingSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.timeoutIntervalForRequest = 3
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            // Restore the successfully tested v0.4.21 order:
            // 1. a fresh authenticated ADB HTTP answer request;
            // 2. independent guarded Android fallback only if the fresh
            // transport fails and the same ring is still active.
            // A file fallback can consume an entire ringtone window while
            // emitting NO_ACK; never run it *before* this HTTP call.
            self.log(.info, .call, "尝试已验证的 HTTP 直接接听路径",
                     details: ["diagnosis": "ANSWER_HTTP_FIRST"])
            do {
                let (body, response) = try await session.data(for: request)
                let http = (response as? HTTPURLResponse)?.statusCode ?? 0
                // Only these fixed status codes are interpreted. Never log
                // raw server responses, phone identifiers, or bearer tokens.
                let parsed = (try? JSONSerialization.jsonObject(with: body))
                    as? [String: Any]
                if http == 200 && parsed?["result"] as? String == "answer_requested" {
                    if automatic && self.bridgeCursor.session == expectedRingSession &&
                       ((self.livePhoneState == "RINGING" && self.bridgeCursor.lastSequence >= expectedRingSequence) ||
                        (self.livePhoneState == "OFFHOOK" && self.bridgeCursor.lastSequence >= expectedRingSequence)) {
                        self.automaticAnswerAcknowledged = true
                        self.automaticAnswerSession = self.bridgeCursor.session
                        self.autoCallState.markAnswerAttempted()
                        self.autoVoiceCaptureObserved =
                            self.autoVoiceCaptureObserved || self.embeddedVoiceCaptureActive
                        if self.livePhoneState == "OFFHOOK" {
                            self.automaticOffhookSequence = self.bridgeCursor.lastSequence
                            if !self.embeddedVoiceCaptureActive &&
                               self.autoVoiceCaptureObserved &&
                               self.embeddedVoiceBrowser.voiceSessionActuallyEnded {
                                self.scheduleAutomaticHangupAfterVoiceEnds()
                            }
                        }
                    }
                    self.answerCallStatus = "已向 Android 发出接听请求；请确认手机状态转为 OFFHOOK，再启动 GPT 音频"
                    self.log(.info, .system, "用户主动请求接听当前响铃电话",
                             details: ["result": "ANSWER_REQUESTED"])
                } else {
                    if automatic { self.automaticAnswerRequested = http == 202 }
                    switch http {
                    case 202:
                        self.answerCallStatus = "手机端接听 API 仍在执行，等待 OFFHOOK，不重复接听"
                    case 403:
                        self.answerCallStatus = "手机拒绝接听：请在 Companion 授权「接听电话」"
                    case 404:
                        self.answerCallStatus = "手机 Companion 不支持电话接听接口，请通过一键更新安装内置最新版"
                    case 409:
                        self.answerCallStatus = "手机当前并未响铃；不会接听其它通话"
                    case 503:
                        self.answerCallStatus = "手机系统暂不允许外部接听，请在手机屏幕上手动点击接听"
                    default:
                        self.answerCallStatus = "接听请求未成功；请在手机上检查通话状态"
                    }
                    self.log(.warn, .system, "Android 拒绝接听请求",
                             details: ["reason": "MANUAL_ANSWER_REJECTED",
                                       "http": "\(http)"])
                }
            } catch {
                // The direct fresh-forward HTTP command failed. Only now try
                // a single session/sequence-guarded Android-local fallback.
                // Never send arbitrary headset keys or answer another ring.
                if automatic && !expectedRingSession.isEmpty &&
                   expectedRingSequence > 0 {
                    let result = await Task.detached(priority: .userInitiated) {
                        ADBInspector.answerRingingViaPrivateLocalShell(
                            at: path, expectedSession: expectedRingSession,
                            expectedSequence: expectedRingSequence,
                            expectedSerial: link.serial)
                    }.value
                    if result == "ANSWER_FALLBACK_REQUESTED" &&
                       self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession, expectedSequence: expectedRingSequence) {
                        return
                    }
                    self.automaticAnswerRequested = false
                    self.answerCallStatus = result == "ANSWER_FALLBACK_PERMISSION_REQUIRED"
                        ? "Android 未授予接听电话权限；请在手机 Companion 中允许电话权限"
                        : result == "ANSWER_FALLBACK_WORKER_INACTIVE"
                            ? "Android 私有接听服务未运行；需要恢复手机端监听服务"
                            : result == "ANSWER_FALLBACK_RING_CHANGED"
                                ? "这通来电已结束或改变，安全取消迟到的接听命令"
                                : "接听转发失败，Android 本机路径也未确认；本次未自动接听"
                    self.log(.warn, .call, "电话接听双路径失败",
                             details: ["reason": "MANUAL_ANSWER_TIMEOUT",
                                       "fallback": result,
                                       "httpErrorDomain": (error as NSError).domain,
                                       "httpErrorCode": "\((error as NSError).code)",
                                       "transport": self.bridgeUsingFileFallback ? "ADB_FILE" : "ADB_HTTP"])
                } else {
                    if automatic { self.automaticAnswerRequested = false }
                    self.answerCallStatus =
                        "手机接听接口超时或连接中断；请核对手机当前状态"
                    self.log(.warn, .system, "人工接听请求网络失败",
                             details: ["reason": "MANUAL_ANSWER_TIMEOUT"])
                }
            }
        }
    }

    func prepareLogCleanup(days: Int) -> Bool {
        guard !phoneDiagnosticsCollecting else { return false }
        do {
            let preview = try (days == 0
                ? logs.previewAllLogs()
                : logs.previewCleanup(olderThanDays: days))
            let size = ByteCountFormatter.string(fromByteCount: preview.totalBytes, countStyle: .file)
            cleanupPreviewText = days == 0
                ? "将删除全部 \(preview.fileCount) 个 Mac 应用日志文件（含今天），共 \(size)，并尝试清空已授权手机的应用日志。录音、设置和系统日志不受影响。"
                : "将删除 \(preview.fileCount) 个旧日志文件，共 \(size)。今天及最近 \(days) 天的日志保留。"
            return true
        } catch {
            alertText = "无法计算旧日志清理范围：\((error as NSError).localizedDescription)"
            return false
        }
    }

    func cleanOldLogs(days: Int) {
        guard !phoneDiagnosticsCollecting else { return }
        do {
            let deleted = try (days == 0
                ? logs.clearAllLogs()
                : logs.cleanup(olderThanDays: days))
            events = (try? logs.readRecent(limit: 150)) ?? []
            lastError = events.first(where: { $0.level == .error })
            cleanupPreviewText = "已清理 \(deleted.fileCount) 个应用日志文件"
            if days == 0 {
                // Do not immediately recreate an events-*.jsonl file after a clear-all.
                logger.info("用户主动清空本应用全部本地 JSONL 日志（系统 OSLog 不可由应用删除）")
                phoneDiagnosticsPreview = ""
                liveCallEvents.removeAll()
                let safeToClear = !liveVoiceActive && !liveVoiceStarting && !adbInstalling &&
                                  !answerCallBusy && livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
                guard safeToClear else {
                    phoneDiagnosticsStatus = "手机正在通话或安装中，未清理手机日志"
                    alertText = "Mac 应用日志已清空；手机日志未清理。"
                    return
                }
                phoneDiagnosticsCollecting = true
                phoneDiagnosticsStatus = "正在清空手机应用日志…"
                let path = selectedADBPath, serial = bridgeLink?.serial
                Task { [weak self] in
                    let result = await Task.detached(priority: .utility) {
                        ADBInspector.clearPhoneDiagnostics(at: path, expectedSerial: serial)
                    }.value
                    guard let self else { return }
                    self.phoneDiagnosticsCollecting = false
                    self.phoneDiagnosticsStatus = result == "CLEARED"
                        ? "手机应用日志已清空" : "手机日志未确认清空：" + result
                    self.alertText = "Mac 全部应用日志已清空（\(deleted.fileCount) 个文件）。\n" + self.phoneDiagnosticsStatus + "\n系统日志、录音、设置及此前导出的 ZIP 保留；新事件会正常记录。"
                }
            } else {
                log(.info, .diagnostic, "用户手动清理旧日志",
                    details: ["retentionDays": "\(days)",
                              "removedFiles": "\(deleted.fileCount)",
                              "removedBytes": "\(deleted.totalBytes)"])
                alertText = "已清理 \(deleted.fileCount) 个旧日志文件；最近 \(days) 天仍保留。"
            }
        } catch {
            log(.error, .diagnostic, "手动清理旧日志失败",
                details: ["errorCode": "\((error as NSError).code)"])
            alertText = "清理旧日志失败，请检查日志文件夹权限。"
        }
    }

    func inspectADB() {
        guard !adbChecking else { return }
        adbChecking = true
        adbStatus = "检测 ADB 中……"
        let selectedPath = selectedADBPath
        let generation = adbScanGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = ADBInspector.inspect(at: selectedPath)
            let description = ADBInspector.discoveryLabel(at: selectedPath)
            await MainActor.run {
                guard let self else { return }
                guard generation == self.adbScanGeneration,
                      selectedPath == self.selectedADBPath else { return }
                self.adbChecking = false
                self.adbStatus = result.status
                self.adbDiscoveryDescription = description
                self.lastADBScanAt = Date()
                self.adbWasAuthorized = result.authorized == 1
                self.adbScanSignature = "\(result.installed)/\(result.authorized)/\(result.unauthorized)/\(result.offline)/\(description)"
                self.nextADBScanAt = Date().addingTimeInterval(
                    self.bridgeLink == nil ? (result.offline > 0 ? 1.0 : 2.5) :
                    BridgeRetryPolicy.adbScanInterval(authorizedDevices: result.authorized,
                                                       recentlySynced: false))
                if result.authorized == 1 && self.liveSyncEnabled && self.bridgeLink == nil {
                    self.resetBridgeRetry()
                    self.pollLiveBridge()
                } else if result.offline > 0 && result.authorized == 0 {
                    Task.detached(priority: .utility) {
                        _ = ADBInspector.reconnectOffline(at: selectedPath)
                    }
                }
                self.log(.info, .system, "Android ADB 自检完成（不读取设备序列号和电话音频）",
                    details: ["adbInstalled": "\(result.installed)",
                              "authorizedCount": "\(result.authorized)",
                              "unauthorizedCount": "\(result.unauthorized)",
                              "offlineCount": "\(result.offline)"])
            }
        }
    }


    /// Embedded APK metadata is generated from Android build.gradle.kts
    /// during packaging and validated against the actual APK in CI.
    var embeddedAPKVersionLabel: String {
        guard let path = Bundle.main.resourceURL?
                .appendingPathComponent("SIMAI-Companion-version.txt"),
              let text = try? String(contentsOf: path, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return "版本未知（安装包未带版本元数据）" }
        return text
    }

    @Published var installedCompanionVersion = "尚未查询"

    func inspectInstalledCompanionVersion() {
        let adb = selectedADBPath
        Task.detached(priority: .utility) { [weak self] in
            let version = ADBInspector.installedCompanionVersion(at: adb)
            await MainActor.run {
                self?.installedCompanionVersion = version
            }
        }
    }

    var embeddedAPKSigningStatus: String {
        guard let resource = Bundle.main.resourceURL?
                .appendingPathComponent("SIMAI-Android-Signing.txt"),
              let data = try? String(contentsOf: resource, encoding: .utf8) else {
            return "签名来源未知；升级前请确认新旧 APK 签名一致"
        }
        switch data.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "STABLE_SECRET_SIGNING":
            return "固定签名构建：同一证书的后续升级可保留应用数据"
        case "EPHEMERAL_DEBUG_SIGNING":
            return "临时 Debug 签名：可能无法覆盖旧版，遇到不兼容绝不自动清空数据"
        default:
            return "签名状态无法验证；请勿仅为升级而直接清空手机数据"
        }
    }

    var embeddedAPKAvailable: Bool {
        guard let bundle = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(
            atPath: bundle.appendingPathComponent("SIMAI-Companion.apk").path)
    }

    func selectADB() {
        let panel = NSOpenPanel()
        panel.title = "选择 Android SDK platform-tools 文件夹中的 adb"
        panel.message = "请选中 adb 可执行文件，而不是文件夹。路径只保存在本机偏好设置中。"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "使用此 adb"
        if panel.runModal() == .OK, let url = panel.url {
            guard url.lastPathComponent == "adb",
                  FileManager.default.isExecutableFile(atPath: url.path) else {
                alertText = "所选文件必须是可执行的 adb，请选择 platform-tools/adb。"
                return
            }
            closeLiveBridge()
            resetBridgeRetry()
            adbScanGeneration += 1
            adbChecking = false
            nextADBScanAt = .distantPast
            selectedADBPath = url.path
            UserDefaults.standard.set(url.path, forKey: "SIMAI_ADB_PATH")
            log(.info, .system, "用户手动设置 ADB 路径（路径不写入诊断日志）")
            autoInspectADBIfNeeded(force: true)
            pollLiveBridge()
        }
    }

    func resetADBSelection() {
        closeLiveBridge()
        resetBridgeRetry()
        adbScanGeneration += 1
        adbChecking = false
        nextADBScanAt = .distantPast
        selectedADBPath = ""
        UserDefaults.standard.removeObject(forKey: "SIMAI_ADB_PATH")
        log(.info, .system, "ADB 切换为自动路径检测")
        autoInspectADBIfNeeded(force: true)
        pollLiveBridge()
    }

    /// Hangs up the current active or ringing call.
    /// Can be called manually from the UI or shortcuts, or automatically.
    func hangupCurrentCall() {
        log(.info, .call, "用户触发挂断电话")
        autoCallStatus = "正在挂断当前电话……"

        // Immediately stop live voice and restore system audio
        if liveVoiceActive || liveVoiceStarting {
            stopLiveVoice()
        }
        restoreAutomaticGPTOutput(forceInput: true, userRequested: false)

        let path = selectedADBPath
        let existingLink = bridgeLink
        let expectedSession = bridgeCursor.session
        let expectedSequence = bridgeCursor.lastSequence

        Task { [weak self] in
            guard let self else { return }

            if self.useShizukuWiFi {
                guard let transport = self.shizukuTransport, !expectedSession.isEmpty, expectedSequence > 0 else {
                    self.autoCallStatus = "安全 Wi-Fi 尚未连接"; return
                }
                do {
                    let (status, data) = try await transport.request("/call/hangup", method: "POST", session: expectedSession, sequence: expectedSequence)
                    let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    self.autoCallStatus = status == 200 && result?["result"] as? String == "hangup_requested"
                        ? "Shizuku 挂断请求成功" : "Shizuku 挂断未确认（HTTP \(status)）"
                } catch { self.autoCallStatus = "Shizuku 挂断请求失败" }
                self.pollLiveBridge()
                return
            }

            // 1. Try HTTP hangup via ADB forward if link is available
            if let link = existingLink, let url = URL(string: "http://127.0.0.1:\(link.localPort)/call/hangup") {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 2
                request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
                request.setValue(expectedSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
                request.setValue(String(expectedSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
                request.setValue("0", forHTTPHeaderField: "Content-Length")
                _ = try? await URLSession.shared.data(for: request)
            }

            // 2. Perform ADB shell hangup (cmd telecom end-call / telecom end-call / keyevent 6)
            let result = await Task.detached(priority: .userInitiated) {
                ADBInspector.hangupCall(at: path)
            }.value

            await MainActor.run {
                self.log(.info, .call, "已执行挂断电话指令", details: ["result": result])
                self.autoCallStatus = "已向手机发送挂断指令（\(result)）"
                self.pollLiveBridge()
            }
        }
    }

    func openPhonePermissionSettings() {
        let path = selectedADBPath
        Task.detached(priority: .utility) { [weak self] in
            let outcome = ADBInspector.openCompanionSettings(at: path)
            await MainActor.run {
                guard let self else { return }
                self.apkInstallStatus = outcome.status
                self.log(outcome.succeeded ? .info : .warn, .system,
                         "用户要求打开手机应用系统权限页面",
                         details: ["success": "\(outcome.succeeded)"])
            }
        }
    }

    func installAndroidCompanion() {
        guard !adbInstalling, !appUpdating, !feishuSyncBusy, !wifiTrustImporting,
              !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let resource = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: resource.path) else {
            alertText = "当前 App 未包含 Android 伴侣 APK；请下载 GitHub 最新完整测试包。"
            return
        }
        pendingFeishuRestore = nil
        closeLiveBridge()
        // An explicit one-click user action grants only Android phone
        // state + answer/hangup via the already authorized single ADB phone.
        // If the OEM blocks this, the Companion offers Android's own consent
        // dialog. Never request SMS or erase existing app data.
        adbInstalling = true
        apkInstallStatus = "正在通过已授权 USB 或无线 ADB 更新 APK；如 vivo 要求系统确认，请在手机上确认……"
        let adb = selectedADBPath
        log(.info, .system, "用户确认开始安装或覆盖 Android 伴侣 APK",
            details: ["bundleVersion": embeddedAPKVersionLabel,
                      "scope": "PHONE_STATUS_AND_ANSWER_HANGUP"])
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = ADBInspector.install(at: adb, apk: resource)
            await MainActor.run {
                guard let self else { return }
                self.adbInstalling = false
                self.apkInstallStatus = outcome.status
                if outcome.succeeded { self.inspectInstalledCompanionVersion() }
                self.log(outcome.succeeded ? .info : .warn, .system,
                    outcome.succeeded ? "Android APK 安装成功" : "Android APK 安装失败",
                    details: ["success": "\(outcome.succeeded)",
                              "reason": outcome.status])
                self.alertText = outcome.status
                self.inspectADB()
                if outcome.succeeded && FeishuWebhookStore.load() != nil {
                    self.restoreFeishuAfterAPKInstall()
                }
                self.pollLiveBridge()
            }
        }
    }


    /// Separate opt-in action because uninstall permanently removes companion app data.
    func reinstallAndroidCompanionAfterConfirmation() {
        guard !adbInstalling, !appUpdating, !feishuSyncBusy, !wifiTrustImporting, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let apk = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: apk.path) else {
            alertText = "未找到内置 APK"
            return
        }
        pendingFeishuRestore = nil
        closeLiveBridge()
        adbInstalling = true
        apkInstallStatus = "已确认清空旧版数据，正在重装；如有系统提示请在手机上确认……"
        let adbPath = selectedADBPath
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = ADBInspector.reinstallAfterSignatureChange(at: adbPath, apk: apk)
            await MainActor.run {
                guard let self else { return }
                self.adbInstalling = false
                self.apkInstallStatus = outcome.status
                self.alertText = outcome.status
                self.log(outcome.succeeded ? .info : .warn, .system,
                         "用户确认的 Android 伴侣重装操作结束",
                         details: ["success": "\(outcome.succeeded)"])
                self.inspectADB()
                if outcome.succeeded && FeishuWebhookStore.load() != nil {
                    // A reinstall may replace phone trust. Never silently
                    // transfer credentials to a newly paired phone.
                    if self.useShizukuWiFi {
                        self.feishuSyncStatus = "Mac 已保存；重装后请确认手机信任，再手动同步Webhook 配置"
                    } else {
                        self.restoreFeishuAfterAPKInstall()
                    }
                }
                self.pollLiveBridge()
            }
        }
    }

    func runMicrophoneTest() {
        let state = AVCaptureDevice.authorizationStatus(for: .audio)
        switch state {
        case .authorized: startProbe()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted { self.startProbe() }
                    else { self.handleMicDenied() }
                }
            }
        default: handleMicDenied()
        }
    }

    private func handleMicDenied() {
        probeStatus = "麦克风权限未授权"
        audio.microphonePermission = AudioInspector.microphonePermission()
        log(.error, .audio, "用户未授权麦克风输入测试", code: .microphoneDenied)
    }

    private func startProbe() {
        guard !isAudioTestRunning else { return }
        isAudioTestRunning = true
        probeStatus = "测量中（1.5 秒，不录音）"
        log(.info, .audio, "用户发起麦克风电平测试（不会保存音频）")
        microphoneProbe.run { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isAudioTestRunning = false
                switch result {
                case .success(let value):
                    self.audio.lastProbePeak = value
                    self.audio.microphonePermission = "已授权"
                    self.probeStatus = String(format: "麦克风峰值 RMS %.4f（非 HFP 验证）", value)
                    self.log(.info, .audio, "麦克风电平测试完成", details: ["peakRMS": String(format: "%.4f", value)])
                case .failure(let error):
                    self.probeStatus = "麦克风测试失败"
                    self.log(.error, .audio, "CoreAudio 测试初始化失败", code: .audioTestFailed,
                             details: ["errorDomain": (error as NSError).domain, "errorCode": "\((error as NSError).code)"])
                }
            }
        }
    }

    func restoreAudio() {
        let results = audioInspector.restoreStartupDefaults()
        log(.info, .audio, "用户要求恢复应用启动时的默认音频设备", details: ["summary": results.joined(separator: "; ")])
        alertText = results.isEmpty ? "应用启动时未能读取默认设备，未更改系统设置。" : results.joined(separator: "\n")
        refresh()
    }

    func openLogFolder() {
        NSWorkspace.shared.open(logs.directory)
    }

    func exportDiagnostics() {
        guard !phoneDiagnosticsCollecting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = DiagnosticsExporter.suggestedFileName()
        panel.title = "保存脱敏诊断包"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let context = ExportContext(system: system, audio: audio,
            sessionID: sessionID, recentError: lastError, callState: livePhoneState,
            userReproductionNotes: reproductionNotes)
        let path = selectedADBPath
        let serial = bridgeLink?.serial
        let wireless = useShizukuWiFi ? shizukuTransport : nil
        let wifiSelected = useShizukuWiFi
        let safeToRead = !liveVoiceActive && !liveVoiceStarting && !adbInstalling &&
                         !answerCallBusy && livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
        phoneDiagnosticsCollecting = true
        phoneDiagnosticsStatus = "正在收集手机诊断信息…"
        Task { [weak self] in
            let report: AndroidDiagnosticReport
            if safeToRead {
                if wifiSelected {
                    if let wireless { report = await wireless.collectPhoneDiagnostics() }
                    else { report = AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_NOT_CONNECTED") }
                } else {
                    report = await Task.detached(priority: .utility) {
                        ADBInspector.collectPhoneDiagnostics(at: path, expectedSerial: serial)
                    }.value
                }
            } else {
                report = AndroidDiagnosticReport(status: "SKIPPED_ACTIVE_CALL_OR_INSTALL")
            }
            guard let self else { return }
            self.phoneDiagnosticsCollecting = false
            self.phoneDiagnosticsStatus = "手机日志：\(report.events.count) 条 · \(report.collection["status"] ?? "UNKNOWN")"
            do {
                try DiagnosticsExporter(logs: self.logs).export(context: context, to: destination, android: report)
                self.log(.info, .diagnostic, "诊断 ZIP 已在用户选定路径生成（未上传）",
                    details: ["androidEvents": String(report.events.count), "androidStatus": report.collection["status"] ?? "UNKNOWN"])
                self.alertText = "诊断包已生成。\(self.phoneDiagnosticsStatus)。请检查后再发送。"
            } catch {
                self.log(.error, .diagnostic, "导出诊断 ZIP 失败", code: .exportFailed,
                    details: ["errorCode": "\((error as NSError).code)"])
                self.alertText = "诊断包导出失败，请查看日志。"
            }
        }
    }
}
#endif
