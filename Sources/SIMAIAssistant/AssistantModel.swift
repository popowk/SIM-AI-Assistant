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
    @Published var smsSendBusy = false
    @Published var smsSendStatus = ""
    @Published var appUpdating = false
    @Published var appUpdateVersion = ""
    @Published var availableAppUpdate = false
    @Published var automaticUpdateMode = AutomaticUpdatePolicy.selected(UserDefaults.standard.string(forKey: AutomaticUpdatePolicy.preferenceKey))
    var nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.startupDelay
    @Published var downloadSource = DownloadSource(rawValue: UserDefaults.standard.string(forKey: DownloadSource.preferenceKey) ?? "") ?? .official {
        didSet { UserDefaults.standard.set(downloadSource.rawValue, forKey: DownloadSource.preferenceKey) }
    }
    @Published var updateChannel = UpdateChannel.selected(UserDefaults.standard.string(forKey: UpdateChannel.preferenceKey)) {
        didSet {
            UserDefaults.standard.set(updateChannel.rawValue, forKey: UpdateChannel.preferenceKey)
            if !appUpdating {
                appUpdateStatus = ""
                appUpdateVersion = ""
                availableAppUpdate = false
                nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.startupDelay
            }
        }
    }
    @Published var appUpdateStatus = ""
    @Published var appUpdateDownloadedBytes = 0
    @Published var appUpdateTotalBytes: Int?
    var appUpdateTask: Task<Void, Never>?
    @Published var companionPermissions = CompanionPermissions()

    var webhookDrainBusy = false
    var nextUpdateBackupMaintenance = Date.distantPast
    var updateBackupMaintenanceBusy = false

    @Published var apkInstallStatus = ""
    @Published var pendingAPKVerification: CompanionInspectionPolicy.PendingVerification?
    @Published var liveSyncEnabled = UserDefaults.standard.object(forKey: "SIMAI_LIVE_SYNC") as? Bool ?? true
    @Published var liveBridgeStatus = "正在检查手机连接"
    @Published var livePhoneState = "未连接"
    @Published var connectionTransport = "DISCONNECTED" // "WIFI_DIRECT", "ADB_HTTP", "ADB_FILE", "DISCONNECTED"
    @Published var wifiHost = UserDefaults.standard.string(forKey: "simai_companion_wifi_host") ?? "" {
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
    @Published var shizukuAudioReady = false
    @Published var wifiPairStatus = ShizukuWiFiCredentials.load() == nil ? "等待无线配对" : "已信任手机，自动发现中"
    @Published private(set) var wifiTrustImporting = false
    @Published private(set) var wifiPairingCode = ""
    private var wifiPairingTask: Task<Void, Never>?
    private var nextUSBTrustAttempt = Date.distantPast
    var nextWiFiDiscoveryAttempt = Date.distantPast
    var wifiTrustGeneration = 0
    var wifiCredentials = ShizukuWiFiCredentials.load()
    var shizukuTransport: ShizukuWiFiTransport? {
        ShizukuWiFiTransport(host: wifiHost, credentials: wifiCredentials)
    }
    var phoneAudioTransportReady: Bool {
        PhoneTransportReadiness.ready(wifi: useShizukuWiFi, adbAuthorized: adbWasAuthorized, authenticatedWiFi: wifiDirectActive, shizukuAuthorized: isShizukuReady, shizukuAudioReady: shizukuAudioReady)
    }
    func selectPhoneTransport(_ wifi: Bool) {
        guard wifi != useShizukuWiFi, !smsSendBusy, !liveVoiceActive, !liveVoiceStarting, !answerCallBusy, !webhookSyncBusy,
              !adbInstalling, !wifiTrustImporting, !appUpdating,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        closeLiveBridge()
        bridgeCursor = PhoneBridgeCursor()
        livePhoneState = "未连接"
        connectionTransport = "DISCONNECTED"
        wifiDirectActive = false; shizukuAudioReady = false; isShizukuReady = false
        resetBridgeRetry()
        adbScanGeneration += 1; adbChecking = false
        useShizukuWiFi = wifi
        apkInstallStatus = ""
        wifiTrustGeneration += 1
        nextUSBTrustAttempt = .distantPast
        nextWiFiDiscoveryAttempt = .distantPast
        consecutivePollFailures = 0
        UserDefaults.standard.set(wifi, forKey: "SIMAI_SHIZUKU_WIFI_MODE")
        if !wifi { autoInspectADBIfNeeded(force: true) }
        pollLiveBridge()
    }
    func reestablishWiFiTrust() {
        guard useShizukuWiFi, !smsSendBusy, !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              !wifiTrustImporting, !webhookSyncBusy, !adbInstalling, !appUpdating,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard ShizukuWiFiCredentials.clear() else {
            wifiPairStatus = "无法撤回钥匙串信任，请检查系统授权后重新启动"
            return
        }
        wifiCredentials = nil
        wifiTrustGeneration += 1
        closeLiveBridge(); bridgeCursor = PhoneBridgeCursor()
        wifiDirectActive = false; shizukuAudioReady = false; isShizukuReady = false
        wifiHost = ""
        livePhoneState = "未连接"; connectionTransport = "DISCONNECTED"
        nextUSBTrustAttempt = .distantPast
        nextWiFiDiscoveryAttempt = .distantPast
        consecutivePollFailures = 0
        wifiPairStatus = "请在手机 Companion 点击配对 Mac"
        resetBridgeRetry()
    }
    func startDirectWiFiPairing(_ candidate: WiFiDiscoveryCandidate) {
        guard useShizukuWiFi, wifiCredentials == nil, canPerformPhoneMaintenance,
              let pairing = DirectWiFiPairing(candidate: candidate) else { return }
        wifiTrustImporting = true
        wifiPairingCode = ""
        wifiPairStatus = "正在连接手机配对…"
        let generation = wifiTrustGeneration
        wifiPairingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.wifiPairingTask = nil
                self.wifiTrustImporting = false
                self.wifiPairingCode = ""
            }
            do {
                let (serverNonce, code) = try await pairing.begin()
                try Task.checkCancellation()
                self.wifiPairingCode = code
                self.wifiPairStatus = "请在手机核对并确认配对"
                let deadline = ProcessInfo.processInfo.systemUptime + 90
                while ProcessInfo.processInfo.systemUptime < deadline {
                    try Task.checkCancellation()
                    guard generation == self.wifiTrustGeneration, self.useShizukuWiFi,
                          self.wifiCredentials == nil, !self.callInProgress else { break }
                    if let credential = try await pairing.claim(serverNonce: serverNonce) {
                        try Task.checkCancellation()
                        guard generation == self.wifiTrustGeneration, self.useShizukuWiFi,
                              self.wifiCredentials == nil, !self.callInProgress else { break }
                        guard credential.save() else {
                            self.wifiPairStatus = "钥匙串信任保存失败"
                            return
                        }
                        self.wifiCredentials = credential
                        self.closeLiveBridge()
                        self.bridgeCursor = PhoneBridgeCursor()
                        self.consecutivePollFailures = 0
                        self.wifiHost = candidate.host
                        self.wifiPairStatus = "无线配对成功"
                        self.resetBridgeRetry()
                        self.pollLiveBridge()
                        return
                    }
                    try await Task.sleep(nanoseconds: 800_000_000)
                }
                self.wifiPairStatus = "配对超时，请重新配对"
            } catch {
                self.wifiPairStatus = Task.isCancelled ? "配对已取消" : "配对失败，请先在手机点击配对 Mac，再重试"
            }
        }
    }

    func cancelDirectWiFiPairing() {
        wifiPairingTask?.cancel()
    }

    func importWiFiTrustIfNeeded() {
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
    var consecutivePollFailures: Int = 0
    let maxPollFailuresBeforeDisconnect: Int = 3

    @Published var answerCallBusy = false
    var answerRequestID: UUID?
    @Published var answerCallStatus = ""
    @Published var autoCallEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_AUTO_CALL") as? Bool ?? true
    @Published var localReceptionEnabled = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_RECEPTION")
    @Published var localFallbackEnabled = UserDefaults.standard.bool(forKey: "SIMAI_LOCAL_FALLBACK")
    var localFallbackForCurrentRing = false
    @Published var gptCaptureEnabled = UserDefaults.standard.bool(forKey: "SIMAI_GPT_CAPTURE")
    @Published private(set) var callCaptureAwaitingApproval = false
    @Published private(set) var callCaptureApproved = false
    @Published private(set) var preauthorizedCallCapture = UserDefaults.standard.bool(forKey: "SIMAI_PREAUTHORIZED_CAPTURE_V1")
    func setPreauthorizedCallCapture(_ enabled: Bool) {
        // Only an explicit idle-time user confirmation can enable this policy.
        if enabled {
            guard !liveVoiceActive, !liveVoiceStarting, livePhoneState != "RINGING",
                  livePhoneState != "OFFHOOK", localRecordAudio || localSendTranscript else { return }
            if localSendTranscript {
                guard let saved = WebhookStore.load(),
                      WebhookSettings.validWebhook(saved.webhook) else {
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
    @Published private var localAdditionalPhrases =
        UserDefaults.standard.dictionary(forKey: "SIMAI_LOCAL_ADDITIONAL_PHRASES_V1") as? [String: String] ?? [:]
    var localSpeechPhrases: [String: String] {
        var custom = localAdditionalPhrases
        custom[LocalReceptionPolicy.Reply.greeting.rawValue] = localGreeting
        custom[LocalReceptionPolicy.Reply.goodbye.rawValue] = localGoodbye
        return LocalSpeechPhrases.effective(custom)
    }
    var localSpeechReview: String { LocalSpeechPhrases.review(localSpeechPhrases) }
    var localSpeechApproved: Bool { !approvedLocalSpeech.isEmpty && approvedLocalSpeech == localSpeechReview }

    var canSaveLocalSpeech: Bool {
        !callInProgress && !answerCallBusy && !appUpdating && !adbInstalling
    }

    /// Saving explicitly authorizes exactly the displayed phrases, without
    /// changing recording/forwarding consent or the selected reception mode.
    @discardableResult
    func saveLocalSpeech(_ draft: [String: String]) -> Bool {
        guard canSaveLocalSpeech, let validated = LocalSpeechPhrases.validated(draft) else { return false }
        localGreeting = validated[LocalReceptionPolicy.Reply.greeting.rawValue] ?? LocalReceptionPolicy.Reply.greeting.text
        localGoodbye = validated[LocalReceptionPolicy.Reply.goodbye.rawValue] ?? LocalReceptionPolicy.Reply.goodbye.text
        localAdditionalPhrases = validated.filter {
            $0.key != LocalReceptionPolicy.Reply.greeting.rawValue &&
            $0.key != LocalReceptionPolicy.Reply.goodbye.rawValue
        }
        UserDefaults.standard.set(localAdditionalPhrases, forKey: "SIMAI_LOCAL_ADDITIONAL_PHRASES_V1")
        approveLocalSpeech()
        return true
    }

    func approveLocalSpeech() {
        guard canSaveLocalSpeech else { return }
        approvedLocalSpeech = localSpeechReview
        UserDefaults.standard.set(approvedLocalSpeech, forKey: "SIMAI_APPROVED_LOCAL_SPEECH_V1")
        if localReceptionEnabled || localFallbackEnabled || gptCaptureEnabled { prepareLocalReception() }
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
    @Published var localReceptionReady = false
    @Published var localReceptionStatus = "未准备本地接待引擎"
    @Published var localReceptionText: [String] = []
    @Published var localReceptionPreparing = false
    @Published var localModelDownloading = false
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
    /// Shared presentation guard; operation-specific safety checks remain in their owners.
    var callInProgress: Bool {
        liveVoiceActive || liveVoiceStarting || livePhoneState == "RINGING" || livePhoneState == "OFFHOOK"
    }

    @Published var silenceHangupSeconds = SilenceHangupPolicy.normalized(UserDefaults.standard.object(forKey: "SIMAI_SILENCE_HANGUP") as? Int ?? 0) {
        didSet { UserDefaults.standard.set(silenceHangupSeconds, forKey: "SIMAI_SILENCE_HANGUP") }
    }
    @Published var localModelStatus = LocalModelStore.filesPresent ? "模型已缓存" : "模型未下载"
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
    @Published private(set) var localCaptureStatus = ""
    @Published private(set) var pendingCaptureFinalizations = 0
    @Published var recordingRecoveryBusy = false
    // Never recover a checkpoint created or modified during this app launch.
    let recordingRecoveryCutoff = Date().addingTimeInterval(-5)

    lazy var directBridgeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 3
        return URLSession(configuration: config)
    }()
    @Published var recordingRetentionDays = RecordingMaintenancePolicy.normalized(
        UserDefaults.standard.integer(forKey: "SIMAI_RECORDING_RETENTION_DAYS"))
    var nextRecordingMaintenance = Date.distantPast
    @Published var recordingMaintenanceBusy = false


    var localReceptionEngine: LocalReceptionEngine?
    var localEngineGeneration = UUID()
    var localRingSession = ""
    var localRingSequence = 0
    var manualLocalRingSession = ""
    var manualLocalRingSequence = 0
    var lastLocalReceptionBlock = ""
    var lastWiFiReadinessLog = ""
    var localCallAudioRequested = false
    var localAudioAttemptedForRing = false
    @Published var voiceSessionPrepared = false
    @Published var useEmbeddedVoiceBrowser =
        UserDefaults.standard.object(forKey: "SIMAI_EMBEDDED_VOICE_MODE") as? Bool ?? true
    @Published var embeddedVoiceCaptureActive = false
    @Published var embeddedVoiceStatus = "内嵌 ChatGPT Voice 未启用；登录后将通过 WebKit 验证麦克风采集"
    @Published var autoCallStatus = "自动接听已设为默认，但需要先准备可用的语音会话，避免来电被接起后无人回答"
    @Published var liveBridgeLastSync: Date?
    var lastAdvancingPhoneObservation: Date?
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
    var monitorSelectionIsAutomatic = false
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
    private var recentCallerSignalAt: TimeInterval = -.infinity
    private var recentReplySignalAt: TimeInterval = -.infinity
    private var voiceRecovery = VoiceRecoveryPolicy()
    var userStoppedReceptionForCall = false
    var voiceRecoveryDeadline: TimeInterval?
    private(set) var gptTransportRecovering = false
    private var gptInputRebindAttempted = false
    private var gptInputRebindAt: TimeInterval = -.infinity
    var nextCallWebhookDrainAt = Date.distantPast
    private var voiceRecoveryStartedAt: TimeInterval = -.infinity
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
    @Published var webhookDraft = ""
    @Published var webhookSigningSecretDraft = ""
    @Published var webhookForwardEnabled = true
    @Published var webhookSavedOnMac = false
    @Published var webhookSyncBusy = false
    @Published var webhookSyncStatus = "尚未配置Webhook"
    // A one-shot restore after an explicitly requested APK installation.
    // Do not transfer old credentials to a newly paired phone.
    var pendingWebhookRestore: (trustGeneration: Int, expires: Date)?
    @Published var selectedADBPath = UserDefaults.standard.string(forKey: "SIMAI_ADB_PATH") ?? ""
    @Published var cleanupPreviewText = ""
    @Published var autoLogCleanupEnabled = UserDefaults.standard.object(forKey: "SIMAI_AUTO_LOG_CLEANUP") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoLogCleanupEnabled, forKey: "SIMAI_AUTO_LOG_CLEANUP")
            nextLogCleanupAt = .distantPast
        }
    }
    var nextLogCleanupAt = Date.distantPast
    @Published var isAudioTestRunning = false
    @Published var alertText: String?
    @Published var reproductionNotes = ""
    @Published var exportOpen = false

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    @Published var phoneDiagnosticsCollecting = false
    @Published var phoneDiagnosticsStatus = "导出时自动读取手机日志"
    @Published var phoneDiagnosticsPreview = ""
    let logger = Logger(subsystem: "com.simai.assistant", category: "diagnostics")
    let logs: LogStore
    var audioInspector = AudioInspector()
    let voiceOutputRouter = AutoVoiceOutputRouter()
    let voiceInputRouter = AutoVoiceInputRouter()
    let embeddedVoiceBrowser = EmbeddedChatGPTVoiceBrowser()
    private var embeddedVoiceWindow: NSWindow?
    var embeddedVoiceWindowOpenedByUser = false
    var idleOwnedVoiceCleanupAfter: Date?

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
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false)
            created.contentMinSize = NSSize(width: 380, height: 580)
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
    let microphoneProbe = MicrophoneLevelProbe()
    private(set) var voiceStream: PhoneAudioStream?
    var autoCallState = AutoCallStateMachine()
    private var autoCallAudioRequested = false
    var incomingVoicePending = false
    private var gptAnswerDelay = GPTAnswerDelay()
    /// The current ringing session owns this WebKit Voice page even if the
    /// Android answer response was lost. It is safe to close on real IDLE.
    var autoStartedWebVoiceForRing = false
    // Hand-answered calls may still route PCM, but may NEVER gain the
    // automatic-hangup authority reserved for acknowledged AI answers.
    var currentCallerNumber: String?
    @Published var receptionRules: ReceptionRules = {
        guard let data = UserDefaults.standard.data(forKey: "SIMAI_RECEPTION_RULES") else { return ReceptionRules() }
        if let rules = try? JSONDecoder().decode(ReceptionRules.self, from: data), rules.isValid { return rules }
        // Damaged persisted restrictions must not silently become unrestricted.
        var blocked = ReceptionRules()
        blocked.whitelistOnly = true
        return blocked
    }()
    @Published var callHistoryEnabled = UserDefaults.standard.bool(forKey: "SIMAI_CALL_HISTORY")
    @Published var observedCalls: [ObservedCall] = []
    @Published var callHistoryError = ""
    @Published var healthAlertsEnabled = UserDefaults.standard.bool(forKey: "SIMAI_HEALTH_ALERTS")
    @Published var healthAlertStatus = ""
    var healthAlertPolicy = HealthAlertPolicy()
    var healthAlertBusy = false
    var callHistoryLoaded = false
    var callHistoryTracker = ObservedCallTracker()
    weak var currentCallArchive: LocalCallCapture?
    var observedRingingSession = ""
    var observedRingingSequence = 0
    var observedConnectionSession = ""
    var observedConnectionSequence = -1
    var observedConnectionUptime: TimeInterval?
    var estimatedConnectionUptime: TimeInterval?
    var manualPickupFromTrackedRing = false
    var manualPickupPCMStarts = 0
    var manualPickupPCMRetryAfter = Date.distantPast
    var incomingVoiceBlockedUntilIdle = false
    var incomingPreflightRunning = false
    var incomingPreflightPassed = false
    var incomingVoiceDeadline: Date?
    var previousObservedPhoneState = ""
    // A hang-up is permitted only for this app's acknowledged auto-answer.
    // The Android service independently checks its current session/sequence.
    var automaticAnswerRequested = false
    var automaticAnswerAcknowledged = false
    var automaticAnswerSession = ""
    var automaticOffhookSequence = 0
    var autoVoiceCaptureObserved = false
    var voiceStopCheckGeneration = 0
    @Published var autoHangupBusy = false
    @Published var manualTerminationRequest: ManualCallTermination?
    var autoHangupRequestID: UUID?
    var scheduledVoiceEndGeneration: Int?
    var autoHangupAttempted = false
    private var resumeAIForwardAfterVoicePause = false
    private var resumeAIForwardAfterIsolationRestored = false
    private var voiceSessionID = ""
    private(set) var voiceStreamStopping = false
    private var pendingMicrophonePermission: CallMicrophonePermissionRequest?
    var pendingBlackHoleInstallChannels: Int?
    var nextBlackHoleInstallCheck = Date.distantPast
    var bridgeTimer: Timer?
    var nextIdleMaintenanceAt: TimeInterval = 0
    var wakeObserver: NSObjectProtocol?
    var nextADBScanAt = Date.distantPast
    var adbScanGeneration = 0
    var adbScanSignature = ""
    var adbWasAuthorized = false
    var bridgeLink: ADBBridgeLink?
    var bridgeBusy = false
    var bridgeCursor = PhoneBridgeCursor()
    var bridgeGeneration = 0
    var bridgeUsingFileFallback = false
    @Published var lastAndroidAnswerPermission: Bool?
    var lastAndroidAnswerDiagnostic = ""
    var stateMismatch = CallStateMismatchTracker()
    var pendingAudioClose: (session: String, sequence: Int, at: TimeInterval, rx: Int, tx: Int)?
    var nextHTTPRecoveryAttempt = Date.distantPast
    var bridgeRetryAfter = Date.distantPast
    var bridgeConsecutiveFailures = 0
    var adbTransientMissingScans = 0
    var nextBridgeForwardAttempt = Date.distantPast
    var lastDefaultOutputID = ""
    var nextPhoneMonitorWakeAt = Date.distantPast
    var startupBridgeGraceUntil = Date().addingTimeInterval(30)
    private(set) var sessionID = UUID().uuidString
    var lastError: DiagnosticEvent?

    init() {
        let appSupport = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("SIM-AI-Assistant/logs", isDirectory: true)
        if let primary = try? LogStore(directory: appSupport) {
            logs = primary
        } else {
            // Explicitly use an ephemeral fallback if the user profile is not writable.
            let emergency = FileManager.default.temporaryDirectory.appendingPathComponent("SIMAI-emergency-\(UUID().uuidString)")
            logs = LogStore(deferredDirectory: emergency)
        }
        events = (try? logs.readRecent(limit: 100)) ?? []
        if let saved = WebhookStore.load() {
            webhookDraft = saved.webhook
            webhookSigningSecretDraft = saved.signingSecret
            webhookForwardEnabled = saved.enabled
            webhookSavedOnMac = true
            webhookSyncStatus = "已从 Mac 钥匙串读取配置；如手机尚未同步，请点击同步"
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
                self.resumePendingGPTReturnIfReady()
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
                self.resumePendingGPTReturnIfReady()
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
        if !active { gptAnswerDelay.reset() }
        embeddedVoiceCaptureActive = active
        guard useEmbeddedVoiceBrowser, !localFallbackForCurrentRing, !gptTransportRecovering,
              !userStoppedReceptionForCall else { return }
        if active {
            voiceStopCheckGeneration += 1
            if automaticAnswerAcknowledged { autoVoiceCaptureObserved = true }
            resumePendingGPTReturnIfReady()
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
                    resumeAIForwardAfterVoicePause = autoCallAudioRequested && automaticAnswerAcknowledged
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

    func checkIsolatedReturnSafety() {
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
        resumePendingGPTReturnIfReady()
    }

    /// Readiness callbacks can arrive in either order. Keep the pending intent
    /// until the actual stream accepts the route, not just until one callback fires.
    private func resumePendingGPTReturnIfReady() {
        guard !voiceStreamStopping, useEmbeddedVoiceBrowser, !localFallbackForCurrentRing else { return }
        let pending = resumeAIForwardAfterVoicePause || resumeAIForwardAfterIsolationRestored
        guard pending else { return }
        let ready = embeddedVoiceBrowser.microphoneActive && embeddedVoiceBrowser.isolatedMicrophoneReady &&
            (!isolatedChatGPTOutputEnabled ||
             (embeddedVoiceBrowser.isolatedOutputReady && isSystemOutputSafeForIsolatedReturn()))
        guard VoiceReturnRecoveryPolicy.canResume(
            pending: pending, automaticAudioRequested: autoCallAudioRequested,
            acknowledged: automaticAnswerAcknowledged,
            sameCall: !automaticAnswerSession.isEmpty && automaticAnswerSession == bridgeCursor.session &&
                automaticOffhookSequence > 0 && automaticOffhookSequence == bridgeCursor.lastSequence,
            connected: livePhoneState == "OFFHOOK", active: liveVoiceActive,
            stopped: userStoppedReceptionForCall,
            rebuilding: gptTransportRecovering || voiceRecoveryDeadline != nil,
            monitorReady: aiReplyMonitorEnabled && chatGPTVoiceRouteEnabled, routeReady: ready
        ) else { return }
        if !aiReplyToPhoneEnabled { setAIReplyToPhone(true) }
        guard aiReplyToPhoneEnabled else { return }
        resumeAIForwardAfterVoicePause = false
        resumeAIForwardAfterIsolationRestored = false
        log(.info, .audio, "GPT 音频重新核验通过，已恢复本次通话回传",
            details: ["reason": "GPT_RETURN_RECOVERED"])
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
        pendingMicrophonePermission = nil
        localFallbackForCurrentRing = true
        localCallAudioRequested = true
        localAudioAttemptedForRing = true
        autoCallAudioRequested = false
        voiceStopCheckGeneration += 1
        resumeAIForwardAfterVoicePause = false
        resumeAIForwardAfterIsolationRestored = false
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
        guard !voiceStreamStopping, useEmbeddedVoiceBrowser, isolatedChatGPTOutputEnabled, !localFallbackForCurrentRing,
              !userStoppedReceptionForCall, !gptTransportRecovering, autoCallAudioRequested, automaticAnswerAcknowledged,
              livePhoneState == "OFFHOOK", liveVoiceActive,
              embeddedVoiceBrowser.automaticVoiceButtonEnabled,
              !autoHangupAttempted else { return }
        let now = ProcessInfo.processInfo.systemUptime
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
            if ready && (now - voiceRecoveryStartedAt) >= 2 {
                if !chatGPTVoiceRouteEnabled || !aiReplyMonitorEnabled { enableGPTTwoWayPhoneBridge() }
                else if !aiReplyToPhoneEnabled { setAIReplyToPhone(true) }
                if aiReplyToPhoneEnabled && recentReplySignalAt > voiceRecoveryStartedAt {
                    voiceRecoveryDeadline = nil
                    voiceRecovery.resetObservation()
                    log(.info, .audio, "GPT 恢复后已检测到实际返回声音", details: ["stage": "GPT_RECOVERY_AUDIO_PRESENT"])
                }
            } else {
                let recoverySession = voiceSessionID
                let recoveryStart = voiceRecoveryStartedAt
                embeddedVoiceBrowser.healthCheck { [weak self] in
                    guard let self, self.voiceSessionID == recoverySession,
                          self.voiceRecoveryStartedAt == recoveryStart,
                          self.voiceRecoveryDeadline != nil,
                          !self.voiceStreamStopping, !self.userStoppedReceptionForCall, !self.gptTransportRecovering,
                          self.automaticAnswerAcknowledged, self.livePhoneState == "OFFHOOK",
                          self.automaticAnswerSession == self.bridgeCursor.session,
                          self.automaticOffhookSequence == self.bridgeCursor.lastSequence else { return false }
                    return self.prepareAutomaticGPTOutput()
                }
            }
            return
        }
        guard aiReplyMonitorEnabled || chatGPTVoiceRouteEnabled || voiceRecovery.hasAttempted == false else { return }
        let speakingRecently = (now - recentCallerSignalAt) <= 2
        let persistentInputFailure = gptInputRebindAttempted && (now - gptInputRebindAt) >= 5 && recentReplySignalAt < gptInputRebindAt
        let replyingRecently = (now - recentReplySignalAt) <= 3
        guard voiceRecovery.observe(routeReady: ready && !persistentInputFailure, callerRecentlyAudible: speakingRecently,
                                    replyRecentlyAudible: replyingRecently, now: now) else { return }
        if aiReplyToPhoneEnabled { setAIReplyToPhone(false) }
        voiceStopCheckGeneration += 1
        voiceRecoveryStartedAt = now
        voiceRecoveryDeadline = now + 25
        autoCallStatus = "检测到 GPT 音频异常，正在自动重建 Voice（仅一次）"
        log(.warn, .audio, "自动重建当前 GPT Voice 会话", details: ["reason": "GPT_RECOVERY_RESTART"])
        embeddedVoiceBrowser.restartVoiceForRecovery()
    }

    func checkEmbeddedVoiceHealth() {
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
                resumePendingGPTReturnIfReady()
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
        Task { [weak self] in
            let code = await Task.detached(priority: .userInitiated) {
                let code = PhoneAudioStream.preflightOutputs(physicalOutputID: monitor)
                return code
            }.value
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

    func reactToAutomaticCallState(_ state: String) {
        if state == "RINGING" || state == "OFFHOOK" { cancelAppUpdateForCall() }
        // An explicit stop applies to this call only. Do not restart an
        // engine or answer again due to a delayed callback from this call.
        if state == "IDLE" { userStoppedReceptionForCall = false }
        else if userStoppedReceptionForCall { return }
        if state == "RINGING", autoCallEnabled, !automaticAnswerRequested, !answerCallBusy,
           !automaticReceptionAllowed() {
            // Do not start an AI engine for an excluded ring. A pending
            // preflight can be stopped; never issue a reject/hangup command.
            if incomingVoicePending || autoStartedWebVoiceForRing {
                stopReceptionForCurrentCall()
                _ = automaticReceptionAllowed()
            }
            previousObservedPhoneState = state
            return
        }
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
            if !voiceSessionPrepared {
                beginOnDemandVoiceForRinging()
            }
        }
        if newIdle {
            answerRequestID = nil
            autoHangupRequestID = nil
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
                  CallAnswerReplyPolicy.matches(state: state, session: bridgeCursor.session,
                    sequence: bridgeCursor.lastSequence, ringSession: automaticAnswerSession,
                    ringSequence: observedRingingSequence),
                  observedRingingSession == automaticAnswerSession {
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
        let matchesObservedRing = observedRingingSession == bridgeCursor.session &&
            CallAnswerReplyPolicy.matches(state: state, session: bridgeCursor.session,
                sequence: bridgeCursor.lastSequence, ringSession: observedRingingSession,
                ringSequence: observedRingingSequence)
        let armed = autoCallEnabled && voiceSessionPrepared && browserReady &&
            automaticVoiceReadinessIssues().isEmpty && !adbInstalling &&
            (state != "OFFHOOK" || (matchesObservedRing &&
                (automaticAnswerAcknowledged || (!useShizukuWiFi && automaticAnswerRequested))))
        // Only GPT waits for stable readiness. Local reception returns above.
        if state == "RINGING" && !automaticAnswerRequested && !answerCallBusy {
            let settled = gptAnswerDelay.canAnswer(session: bridgeCursor.session,
                sequence: bridgeCursor.lastSequence, ready: armed && matchesObservedRing,
                now: ProcessInfo.processInfo.systemUptime)
            guard settled else {
                if armed && matchesObservedRing {
                    autoCallStatus = "GPT 已就绪，等待音频稳定后接听（约 3 秒）"
                }
                return
            }
        } else if state != "RINGING" {
            gptAnswerDelay.reset()
        }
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
        voiceStreamStopping = false
        pendingMicrophonePermission = nil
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
        voiceRecoveryStartedAt = -.infinity
        recentCallerSignalAt = -.infinity
        recentReplySignalAt = -.infinity
        ranBlackHoleInputProbe = false
        gptInputRebindAttempted = false
        gptInputRebindAt = -.infinity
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
        let savedWebhook = ((localEngine != nil || wantsGPTCapture) && localSendTranscript) ? WebhookStore.load() : nil
        let validWebhook = savedWebhook.flatMap { WebhookSettings.validWebhook($0.webhook) ? $0 : nil }
        let gptEngine = wantsGPTCapture && localReceptionReady && localReceptionEngine?.isReady == true && (localRecordAudio || validWebhook != nil) ? localReceptionEngine : nil
        let capture = (localEngine != nil || gptEngine != nil) && (localRecordAudio || validWebhook != nil)
            ? LocalCallCapture(recordAudio: localRecordAudio, webhook: validWebhook, gptMode: gptEngine != nil,
                callerNumber: currentCallerNumber, callSession: audioCallSession, callSequence: audioCallSequence,
                observedConnectionUptime: observedConnectionSession == bridgeCursor.session &&
                    observedConnectionSequence == bridgeCursor.lastSequence ? observedConnectionUptime : nil,
                estimatedConnectionUptime: observedConnectionSession == bridgeCursor.session &&
                    observedConnectionSequence == bridgeCursor.lastSequence ? estimatedConnectionUptime : nil) : nil
        currentCallArchive = capture
        let automaticCapture = LocalCaptureConsent.canStartAutomatically(
            configured: capture != nil && preauthorizedCallCapture,
            ownedCall: automaticAnswerAcknowledged && !automaticAnswerSession.isEmpty &&
                automaticAnswerSession == bridgeCursor.session,
            connected: livePhoneState == "OFFHOOK",
            destinationReady: !localSendTranscript || validWebhook != nil)
        callCaptureAwaitingApproval = capture != nil
        callCaptureApproved = false
        localCaptureStatus = ""
        if wantsGPTCapture && gptEngine == nil && (localRecordAudio || localSendTranscript) {
            localCaptureStatus = "本地识别模型或Webhook 配置未就绪，本次 GPT 不录音 / 推送"
        }
        if capture != nil {
            localCaptureStatus = automaticCapture ? "等待自动录音 / 转写" : "等待本次录音授权"
        } else if localEngine != nil {
            localCaptureStatus = localSendTranscript && validWebhook == nil
                ? "Webhook 地址未配置；不发送文字"
                : ""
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
                                      gptAutomaticReception: localEngine == nil && ownedAutomaticCall &&
                                          autoCallAudioRequested && useEmbeddedVoiceBrowser,
                                      silenceSeconds: silenceHangupSeconds) { [weak self] update in
            Task { @MainActor in
                guard let self, self.voiceSessionID == id else { return }
                switch update {
                case .status(let message):
                    self.liveVoiceStatus = message
                case .gptTransportInterrupted:
                    guard !self.userStoppedReceptionForCall, !self.voiceStreamStopping else { break }
                    self.pendingMicrophonePermission = nil
                    self.gptTransportRecovering = true
                    self.voiceStopCheckGeneration += 1
                    self.voiceRecoveryDeadline = nil
                    self.resumeAIForwardAfterVoicePause = false
                    self.resumeAIForwardAfterIsolationRestored = false
                    self.aiReplyToPhoneEnabled = false
                    self.aiReplyMonitorEnabled = false
                    self.chatGPTVoiceRouteEnabled = false
                    self.liveVoiceMicrophoneEnabled = false
                    self.autoCallStatus = "GPT 电话音频中断，正在恢复原通话"
                    self.embeddedVoiceBrowser.stopVoiceSessionIfActive()
                case .gptTransportRecovered:
                    guard self.gptTransportRecovering, !self.userStoppedReceptionForCall,
                          !self.voiceStreamStopping else { break }
                    self.gptTransportRecovering = false
                    guard self.autoCallAudioRequested, self.automaticAnswerAcknowledged,
                          self.livePhoneState == "OFFHOOK", self.automaticAnswerSession == self.bridgeCursor.session,
                          self.automaticOffhookSequence == self.bridgeCursor.lastSequence,
                          self.useEmbeddedVoiceBrowser, self.isolatedChatGPTOutputEnabled,
                          self.embeddedVoiceBrowser.automaticVoiceButtonEnabled else {
                        self.stopLiveVoice()
                        break
                    }
                    self.voiceRecoveryStartedAt = ProcessInfo.processInfo.systemUptime
                    self.voiceRecoveryDeadline = self.voiceRecoveryStartedAt + 25
                    self.recentReplySignalAt = -.infinity
                    self.autoCallStatus = "电话音频已恢复，重新核验 GPT Voice"
                    self.embeddedVoiceBrowser.restartVoiceForRecovery()
                case .handshakeAttempts(let count):
                    self.liveVoiceHandshakeAttempts = count
                case .active:
                    guard self.liveVoiceStarting, !self.voiceStreamStopping,
                          !self.userStoppedReceptionForCall else {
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
                    if !self.voiceStreamStopping && !self.gptTransportRecovering && self.voiceRecoveryDeadline == nil &&
                       self.automaticAnswerAcknowledged && self.livePhoneState == "OFFHOOK" {
                        self.requestAutomaticHangup(reason: "CALLER_PCM_SILENCE")
                    }
                case .gptSilenceLimit:
                    if !self.voiceStreamStopping && !self.gptTransportRecovering && self.voiceRecoveryDeadline == nil &&
                       self.automaticAnswerAcknowledged && self.livePhoneState == "OFFHOOK" &&
                       !self.localFallbackForCurrentRing && self.embeddedVoiceCaptureActive &&
                       self.chatGPTVoiceRouteEnabled && self.aiReplyToPhoneEnabled &&
                       self.voiceStream?.gptSilenceStillEligible == true {
                        self.requestAutomaticHangup(reason: "GPT_BIDIRECTIONAL_PCM_SILENCE")
                    }
                case .downlinkSignal(let peakRMS, let recentRMS):
                    self.liveDownlinkPeakRMS = peakRMS
                    if recentRMS >= 0.012 { self.recentCallerSignalAt = ProcessInfo.processInfo.systemUptime }
                case .replyWindowSignal(let recentRMS):
                    if recentRMS >= 0.002 { self.recentReplySignalAt = ProcessInfo.processInfo.systemUptime }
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
                            Task { [weak self] in
                                let report = await Task.detached(priority: .utility) {
                                    let report = BlackHoleInputProbe.run(duration: 2.0)
                                    return report
                                }.value
                                guard let self, self.voiceSessionID == id, !self.voiceStreamStopping,
                                      !self.userStoppedReceptionForCall, !self.gptTransportRecovering,
                                      self.liveVoiceActive, self.chatGPTVoiceRouteEnabled else { return }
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
                                    self.gptInputRebindAt = ProcessInfo.processInfo.systemUptime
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
                case .finished(let reason, let received, let sent, let endedAt):
                    self.pendingMicrophonePermission = nil
                    self.voiceStreamStopping = true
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
                    // A terminated PCM session must release app-owned input
                    // and output even if the status bridge has not reported IDLE.
                    self.restoreAutomaticGPTOutput(forceInput: true)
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


    /// ChatGPT must output to BlackHole 16ch. Mac speakers/headphones are
    /// chosen separately and never replaced by a virtual device.


    /// Second distinct opt-in required before any captured AI audio can
    /// enter the PSTN. Disabling restores silence rather than re-enabling mic.
    func setAIReplyToPhone(_ enabled: Bool) {
        guard liveVoiceActive, let voiceStream,
              !enabled || (!voiceStreamStopping && !gptTransportRecovering && !userStoppedReceptionForCall) else { return }
        if enabled { pendingMicrophonePermission = nil }
        if !enabled {
            resumeAIForwardAfterIsolationRestored = false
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
        guard !voiceStreamStopping, !localFallbackForCurrentRing, !gptTransportRecovering, !userStoppedReceptionForCall else { return }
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
        guard liveVoiceActive || liveVoiceStarting ||
              livePhoneState == "RINGING" || livePhoneState == "OFFHOOK" else { return }
        answerRequestID = nil
        answerCallBusy = false
        autoHangupRequestID = nil
        autoHangupBusy = false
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
        pendingMicrophonePermission = nil
        let interrupted = gptTransportRecovering
        gptTransportRecovering = false
        voiceRecoveryDeadline = nil
        voiceRecovery = VoiceRecoveryPolicy()
        autoCallAudioRequested = false
        resumeAIForwardAfterIsolationRestored = false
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
        pendingMicrophonePermission = nil
        voiceStreamStopping = true
        gptTransportRecovering = false
        voiceRecoveryDeadline = nil
        resumeAIForwardAfterIsolationRestored = false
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

    /// Permission callbacks authorize one particular stream and phone event.
    /// A later stop, route switch, or new call must not inherit that request.
    func setLiveVoiceMicrophone(_ enabled: Bool) {
        pendingMicrophonePermission = nil
        if !enabled {
            try? voiceStream?.setMicrophone(false)
            liveVoiceMicrophoneEnabled = false
            if liveVoiceActive && !voiceStreamStopping {
                liveVoiceStatus = "电话下行实时播放中 · Mac 麦克风已静音"
                log(.info, .audio, "用户关闭 Mac 电话上行麦克风")
            }
            return
        }
        guard canEnableLiveVoiceMicrophone,
              let request = CallMicrophonePermissionRequest(audioSession: voiceSessionID,
                  phoneSession: bridgeCursor.session, sequence: bridgeCursor.lastSequence) else { return }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: enableLiveVoiceMicrophone()
        case .notDetermined:
            pendingMicrophonePermission = request
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.pendingMicrophonePermission == request else { return }
                    self.pendingMicrophonePermission = nil
                    guard self.canEnableLiveVoiceMicrophone,
                          request.matches(audioSession: self.voiceSessionID,
                              phoneSession: self.bridgeCursor.session,
                              sequence: self.bridgeCursor.lastSequence) else { return }
                    if granted { self.enableLiveVoiceMicrophone() }
                    else { self.handleMicDenied() }
                }
            }
        default: handleMicDenied()
        }
    }

    private var canEnableLiveVoiceMicrophone: Bool {
        liveVoiceActive && !voiceStreamStopping && !userStoppedReceptionForCall &&
            !gptTransportRecovering && !localFallbackForCurrentRing &&
            !aiReplyToPhoneEnabled && livePhoneState == "OFFHOOK" && voiceStream?.isActive == true
    }

    private func enableLiveVoiceMicrophone() {
        guard canEnableLiveVoiceMicrophone, let voiceStream else { return }
        do {
            try voiceStream.setMicrophone(true)
            liveVoiceMicrophoneEnabled = true
            liveVoiceStatus = "双向实时语音已开启（建议佩戴耳机防止回声）"
            log(.info, .audio, "用户主动开启 Mac 实时通话麦克风")
        } catch {
            liveVoiceMicrophoneEnabled = false
            liveVoiceStatus = "Mac 麦克风启动失败，请检查输入设备及权限"
            let err = error as NSError
            log(.warn, .audio, "实时通话麦克风无法启动",
                details: ["errorDomain": err.domain, "errorCode": "\(err.code)"])
        }
    }

    /// Embedded APK metadata is generated from Android build.gradle.kts
    /// during packaging and validated against the actual APK in CI.


    @Published var installedCompanionVersion = "待连接"
    @Published var companionVersionRequestID: UUID?
    var nextCompanionVersionCheck: TimeInterval = 0





}
#endif
