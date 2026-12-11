#if os(macOS)
import AppKit
import Foundation
import SIMAICore

/// ADB selection and Android Companion installation/inspection actions.
/// All user-visible state remains owned by AssistantModel.
@MainActor
extension AssistantModel {
    // Bundle metadata is immutable for the lifetime of this process.
    // Avoid reading and regex-parsing the same file on every SwiftUI refresh.
    private static let embeddedAPKMetadata: (label: String, code: Int?) = {
        guard let path = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion-version.txt"),
              let text = try? String(contentsOf: path, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return ("版本未知（安装包未带版本元数据）", nil) }
        let code = text.range(of: #"versionCode\s+([0-9]+)"#, options: .regularExpression)
            .flatMap { String(text[$0]).split(whereSeparator: { !$0.isNumber }).last }
            .flatMap { Int($0) }
        return (text.replacingOccurrences(of: "versionCode ", with: "Build "), code)
    }()

    var embeddedAPKVersionLabel: String { Self.embeddedAPKMetadata.label }
    var embeddedAPKVersionCode: Int? { Self.embeddedAPKMetadata.code }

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

    var canPerformPhoneMaintenance: Bool {
        ReceptionMaintenancePolicy.permitsCallSensitiveOperation(
            state: livePhoneState, audioActive: liveVoiceActive, audioStarting: liveVoiceStarting,
            answering: answerCallBusy, installing: adbInstalling, updating: appUpdating)
            && !wifiTrustImporting && !webhookSyncBusy && !smsSendBusy
    }

    var companionAction: CompanionVersionStatus.Action {
        guard useShizukuWiFi ? wifiDirectActive : adbWasAuthorized else { return .unknown }
        return CompanionVersionStatus.action(installed: CompanionVersionStatus.parseLabel(installedCompanionVersion),
            absent: installedCompanionVersion == "未安装", bundledCode: embeddedAPKVersionCode)
    }

    var companionActionTitle: String {
        if adbInstalling { return "安装/更新中…" }
        if pendingAPKVerification != nil { return "正在确认安装结果…" }
        switch companionAction {
        case .install: return "安装 APK"
        case .update: return "更新 APK"
        case .current: return "已是内置版本"
        case .newer: return "手机版本较新"
        case .unknown: return "检查 APK 版本"
        }
    }

    var canUseCompanionAction: Bool {
        guard canPerformPhoneMaintenance, embeddedAPKAvailable, pendingAPKVerification == nil,
              useShizukuWiFi ? wifiDirectActive : adbWasAuthorized else { return false }
        switch companionAction {
        case .current, .newer: return false
        case .unknown: return companionVersionRequestID == nil
        default: return !useShizukuWiFi || livePhoneState == "IDLE"
        }
    }

    func performCompanionAction() {
        guard canUseCompanionAction else { return }
        if companionAction == .unknown { inspectInstalledCompanionVersion(); return }
        installAndroidCompanion()
    }

    func inspectADB() {
        guard !adbChecking, !useShizukuWiFi, canPerformPhoneMaintenance else { return }
        adbChecking = true
        adbStatus = "检测 ADB 中……"
        let selectedPath = selectedADBPath
        let generation = adbScanGeneration
        Task { [weak self] in
            let (result, description) = await Task.detached(priority: .userInitiated) {
                let result = ADBInspector.inspect(at: selectedPath)
                let description = ADBInspector.discoveryLabel(at: selectedPath)
                return (result, description)
            }.value
            guard let self else { return }
            guard generation == self.adbScanGeneration,
                  selectedPath == self.selectedADBPath else { return }
            self.adbChecking = false
            self.adbStatus = result.status
            self.adbDiscoveryDescription = description
            self.lastADBScanAt = Date()
            self.adbWasAuthorized = result.authorized == 1
            if result.authorized == 1 { self.inspectInstalledCompanionVersion() }
            else {
                self.companionVersionRequestID = nil
                self.nextCompanionVersionCheck = 0
                self.installedCompanionVersion = "待连接"
                self.companionPermissions = .init()
            }
            self.adbScanSignature = "\(result.installed)/\(result.authorized)/\(result.unauthorized)/\(result.offline)/\(description)"
            self.nextADBScanAt = ProcessInfo.processInfo.systemUptime + (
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

    func expirePendingAPKVerification() {
        guard let pending = pendingAPKVerification,
              !pending.isActive(wifi: useShizukuWiFi, trustGeneration: wifiTrustGeneration,
                                now: ProcessInfo.processInfo.systemUptime) else { return }
        pendingAPKVerification = nil
        apkInstallStatus = "安装结果未确认；请先检查手机版本和系统安装页面，再决定是否重试"
        nextCompanionVersionCheck = 0
    }

    func inspectInstalledCompanionVersion(force: Bool = true) {
        expirePendingAPKVerification()
        guard !adbInstalling, !appUpdating, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, livePhoneState != "RINGING", livePhoneState != "OFFHOOK",
              companionVersionRequestID == nil,
              force || ProcessInfo.processInfo.systemUptime >= nextCompanionVersionCheck else { return }
        let wifi = useShizukuWiFi
        let transport = wifi ? shizukuTransport : nil
        guard wifi ? (wifiDirectActive && transport != nil) : adbWasAuthorized else { return }
        let requestID = UUID()
        let generation = bridgeGeneration
        let trustGeneration = wifiTrustGeneration
        let adb = selectedADBPath
        let serial = bridgeLink?.serial
        companionVersionRequestID = requestID
        nextCompanionVersionCheck = ProcessInfo.processInfo.systemUptime + (pendingAPKVerification == nil ? 60 : 5)
        Task { [weak self] in
            let version: String
            let permissions: CompanionPermissions
            var wifiInspection: CompanionInspectionPolicy.WiFiInspection?
            if let transport {
                if let observed = await transport.inspectCompanion() {
                    wifiInspection = observed
                    version = observed.version.label
                    permissions = observed.permissions
                } else {
                    version = "版本未确认"
                    permissions = .init()
                }
            } else {
                let inspected = await Task.detached(priority: .utility) {
                    ADBInspector.inspectCompanion(at: adb, expectedSerial: serial)
                }.value
                version = inspected.0
                permissions = inspected.1
            }
            guard let self, self.companionVersionRequestID == requestID else { return }
            defer { self.companionVersionRequestID = nil }
            guard !self.adbInstalling, !self.appUpdating, self.useShizukuWiFi == wifi,
                  self.bridgeGeneration == generation,
                  self.wifiTrustGeneration == trustGeneration,
                  self.selectedADBPath == adb,
                  wifi ? self.wifiDirectActive : self.adbWasAuthorized else { return }
            if self.installedCompanionVersion != version { self.installedCompanionVersion = version }
            if self.companionPermissions != permissions { self.companionPermissions = permissions }
            self.expirePendingAPKVerification()
            if let pending = self.pendingAPKVerification {
                if let observed = wifiInspection, pending.confirms(observed) {
                    self.pendingAPKVerification = nil
                    self.apkInstallStatus = "重新连接后已确认安装成功：\(observed.version.label)"
                    self.log(.info, .system, "已通过后续无线版本检查确认 APK 安装", details: ["stage": "LATE_APK_VERIFIED"])
                } else {
                    self.nextCompanionVersionCheck = ProcessInfo.processInfo.systemUptime + 5
                    if wifiInspection?.manualInstallConfirmation == true {
                        self.apkInstallStatus = "等待手机系统安装确认；不需要再次点击更新"
                    }
                }
            } else if !version.hasPrefix("v") {
                self.nextCompanionVersionCheck = ProcessInfo.processInfo.systemUptime + 15
            }
        }
    }

    func selectADB() {
        guard canPerformPhoneMaintenance else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Android SDK platform-tools 文件夹中的 adb"
        panel.message = "请选中 adb 可执行文件，而不是文件夹。路径只保存在本机偏好设置中。"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "使用此 adb"
        if panel.runModal() == .OK, let url = panel.url {
            guard canPerformPhoneMaintenance else { return }
            guard url.lastPathComponent == "adb",
                  FileManager.default.isExecutableFile(atPath: url.path) else {
                alertText = "所选文件必须是可执行的 adb，请选择 platform-tools/adb。"
                return
            }
            closeLiveBridge()
            resetBridgeRetry()
            adbScanGeneration += 1
            adbChecking = false
            nextADBScanAt = 0
            selectedADBPath = url.path
            UserDefaults.standard.set(url.path, forKey: "SIMAI_ADB_PATH")
            log(.info, .system, "用户手动设置 ADB 路径（路径不写入诊断日志）")
            autoInspectADBIfNeeded(force: true)
            pollLiveBridge()
        }
    }

    func resetADBSelection() {
        guard canPerformPhoneMaintenance else { return }
        closeLiveBridge()
        resetBridgeRetry()
        adbScanGeneration += 1
        adbChecking = false
        nextADBScanAt = 0
        selectedADBPath = ""
        UserDefaults.standard.removeObject(forKey: "SIMAI_ADB_PATH")
        log(.info, .system, "ADB 切换为自动路径检测")
        autoInspectADBIfNeeded(force: true)
        pollLiveBridge()
    }

    func openPhonePermissionSettings() {
        guard canPerformPhoneMaintenance, !useShizukuWiFi else { return }
        let path = selectedADBPath
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) {
                let outcome = ADBInspector.openCompanionSettings(at: path)
                return outcome
            }.value
            guard let self else { return }
            self.apkInstallStatus = outcome.status
            self.log(outcome.succeeded ? .info : .warn, .system,
                     "用户要求打开手机应用系统权限页面",
                     details: ["success": "\(outcome.succeeded)"])
        }
    }

    var canTestAPKReinstall: Bool {
        pendingAPKVerification == nil && canPerformPhoneMaintenance && useShizukuWiFi && wifiDirectActive &&
        livePhoneState == "IDLE" && companionAction == .current &&
        (embeddedAPKVersionCode ?? 0) >= 62 && embeddedAPKAvailable
    }

    func installAndroidCompanion(reinstallTest: Bool = false) {
        expirePendingAPKVerification()
        guard canPerformPhoneMaintenance, pendingAPKVerification == nil,
              reinstallTest ? canTestAPKReinstall : (companionAction == .install || companionAction == .update) else { return }
        guard !adbInstalling, !appUpdating, !webhookSyncBusy, !webhookDrainBusy,
              !phoneDiagnosticsCollecting, !wifiTrustImporting,
              !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let resource = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: resource.path) else {
            alertText = "当前 App 未包含 Android 伴侣 APK；请下载 GitHub 最新完整测试包。"
            return
        }

        companionVersionRequestID = nil
        nextCompanionVersionCheck = 0

        if useShizukuWiFi {
            guard wifiDirectActive, livePhoneState == "IDLE", let transport = shizukuTransport else {
                apkInstallStatus = "请先连接已信任的 Shizuku Wi-Fi 手机，并确认通话状态为空闲"
                return
            }
            guard let expectedVersionCode = embeddedAPKVersionCode else {
                apkInstallStatus = "无法读取内置 APK 版本号，已取消更新"
                return
            }
            let trustGeneration = wifiTrustGeneration
            adbInstalling = true
            apkInstallStatus = "正在通过 Shizuku Wi-Fi 上传 APK；手机将校验包名、版本、签名和 SHA-256……"
            log(.info, .system, "用户确认通过 Shizuku Wi-Fi 更新 Android Companion",
                details: ["bundleVersion": embeddedAPKVersionLabel,
                          "transport": "PINNED_TLS_SHIZUKU",
                          "scope": "SAME_PACKAGE_SAME_SIGNER_REPLACE"])
            Task { [weak self] in
                let confirmationMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        if let inspected = await transport.inspectCompanion(), inspected.manualInstallConfirmation {
                            guard !Task.isCancelled, let self, self.adbInstalling else { return }
                            self.apkInstallStatus = "等待手机系统安装确认；确认后自动完成更新，不需要再次点击更新"
                        }
                        do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                        catch { return }
                    }
                }
                defer { confirmationMonitor.cancel() }
                let outcome = await transport.installCompanionAPK(
                    at: resource, expectedVersionCode: expectedVersionCode, reinstallTest: reinstallTest)
                confirmationMonitor.cancel()
                guard let self else { return }
                self.adbInstalling = false
                self.apkInstallStatus = reinstallTest
                    ? (outcome.didInstall && outcome.succeeded ? "覆盖安装测试成功；已核验新的安装时间" : "覆盖安装测试：" + outcome.status)
                    : outcome.status
                if let version = outcome.installedVersion {
                    self.installedCompanionVersion = version
                }
                if let permissions = outcome.permissions {
                    self.companionPermissions = permissions
                }
                self.log(outcome.succeeded ? .info : .warn, .system,
                    outcome.succeeded ? "Shizuku Wi-Fi APK 更新已确认" : "Shizuku Wi-Fi APK 更新未确认",
                    details: ["success": String(outcome.succeeded),
                              "transport": "PINNED_TLS_SHIZUKU",
                              "reason": outcome.status])
                if outcome.needsVerification, self.useShizukuWiFi, self.wifiTrustGeneration == trustGeneration {
                    self.pendingAPKVerification = .init(expectedCode: expectedVersionCode,
                        previousUpdateTime: outcome.previousUpdateTime, trustGeneration: trustGeneration,
                        now: ProcessInfo.processInfo.systemUptime)
                    self.nextCompanionVersionCheck = 0
                }
                if outcome.didInstall || self.pendingAPKVerification != nil {
                    // App replacement may restart the Android listener. Keep
                    // the paired TLS credentials; only re-discover the same phone.
                    self.wifiDirectActive = false
                    self.shizukuAudioReady = false
                    self.isShizukuReady = false
                    self.lastAdvancingPhoneObservation = nil
                    self.connectionTransport = "DISCONNECTED"
                    self.liveBridgeStatus = outcome.didInstall ? "APK 已更新，正在重新连接手机……" : "正在重新连接手机并确认 APK 安装结果……"
                    self.nextWiFiDiscoveryAttempt = 0
                    self.resetBridgeRetry()
                    self.autoDiscoverWiFiCompanionIfNeeded()
                    self.pollLiveBridge()
                } else {
                    self.inspectInstalledCompanionVersion()
                }
            }
            return
        }

        let expectedSerial = bridgeLink?.serial
        guard let expectedVersionCode = embeddedAPKVersionCode else { return }
        pendingWebhookRestore = nil
        closeLiveBridge()
        // USB / wireless ADB remains the compatibility installer. The
        // Shizuku Wi-Fi route above never falls back to ADB silently.
        adbInstalling = true
        apkInstallStatus = "正在通过已授权 USB 或无线 ADB 更新 APK……"
        let adb = selectedADBPath
        log(.info, .system, "用户确认开始安装或覆盖 Android 伴侣 APK",
            details: ["bundleVersion": embeddedAPKVersionLabel,
                      "scope": "PHONE_STATUS_AND_ANSWER_HANGUP"])
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                let outcome = ADBInspector.install(at: adb, apk: resource, expectedSerial: expectedSerial, expectedVersionCode: expectedVersionCode)
                return outcome
            }.value
            guard let self else { return }
            self.adbInstalling = false
            self.apkInstallStatus = outcome.status
            if let version = outcome.installedVersion { self.installedCompanionVersion = version }
            if let permissions = outcome.permissions { self.companionPermissions = permissions }
            self.inspectInstalledCompanionVersion()
            self.log(outcome.succeeded ? .info : .warn, .system,
                outcome.succeeded ? "Android APK 版本已确认" : "Android APK 安装未确认或失败",
                details: ["success": "\(outcome.succeeded)",
                          "reason": outcome.status])
            self.alertText = outcome.status
            self.inspectADB()
            if outcome.succeeded && outcome.didInstall && WebhookStore.load() != nil {
                self.restoreWebhookAfterAPKInstall()
            }
            self.pollLiveBridge()
        }
    }

    func reinstallAndroidCompanionAfterConfirmation() {
        expirePendingAPKVerification()
        guard pendingAPKVerification == nil else { return }
        guard canPerformPhoneMaintenance, !useShizukuWiFi else { return }
        guard !adbInstalling, !appUpdating, !webhookSyncBusy, !wifiTrustImporting, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let apk = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: apk.path) else {
            alertText = "未找到内置 APK"
            return
        }
        let expectedSerial = bridgeLink?.serial
        guard let expectedVersionCode = embeddedAPKVersionCode else { return }
        pendingWebhookRestore = nil
        closeLiveBridge()
        adbInstalling = true
        apkInstallStatus = "已确认清空旧版数据，正在重装；如有系统提示请在手机上确认……"
        let adbPath = selectedADBPath
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                let outcome = ADBInspector.reinstallAfterSignatureChange(at: adbPath, apk: apk, expectedSerial: expectedSerial, expectedVersionCode: expectedVersionCode)
                return outcome
            }.value
            guard let self else { return }
            self.adbInstalling = false
            self.apkInstallStatus = outcome.status
            if let version = outcome.installedVersion { self.installedCompanionVersion = version }
            if let permissions = outcome.permissions { self.companionPermissions = permissions }
            self.alertText = outcome.status
            self.log(outcome.succeeded ? .info : .warn, .system,
                     "用户确认的 Android 伴侣重装操作结束",
                     details: ["success": "\(outcome.succeeded)"])
            self.inspectADB()
            if outcome.succeeded && outcome.didInstall && WebhookStore.load() != nil {
                // A reinstall may replace phone trust. Never silently
                // transfer credentials to a newly paired phone.
                if self.useShizukuWiFi {
                    self.webhookSyncStatus = "Mac 已保存；重装后请确认手机信任，再手动同步 Webhook 配置"
                } else {
                    self.restoreWebhookAfterAPKInstall()
                }
            }
            self.pollLiveBridge()
        }
    }
}
#endif
