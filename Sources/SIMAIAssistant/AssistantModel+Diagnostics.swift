#if os(macOS)
import AppKit
import Foundation
import UniformTypeIdentifiers
import SIMAICore

/// Phone diagnostics, local log retention and export workflows.
@MainActor
extension AssistantModel {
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
            let report = await PhoneDiagnosticsCollector.collect(
                wifiSelected: wifiSelected, wireless: wireless, adbPath: path, expectedSerial: serial)
            guard let self else { return }
            self.phoneDiagnosticsCollecting = false
            self.phoneDiagnosticsStatus = PhoneDiagnosticsCollector.status(report)
            self.phoneDiagnosticsPreview = PhoneDiagnosticsCollector.preview(report) ?? ""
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
        guard !adbInstalling, !appUpdating, !webhookSyncBusy, !wifiTrustImporting,
              !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let resource = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: resource.path) else {
            alertText = "当前 App 未包含 Android 伴侣 APK；请下载 GitHub 最新完整测试包。"
            return
        }
        pendingWebhookRestore = nil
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
                if outcome.succeeded && WebhookStore.load() != nil {
                    self.restoreWebhookAfterAPKInstall()
                }
                self.pollLiveBridge()
            }
        }
    }


    /// Separate opt-in action because uninstall permanently removes companion app data.
    func reinstallAndroidCompanionAfterConfirmation() {
        guard !adbInstalling, !appUpdating, !webhookSyncBusy, !wifiTrustImporting, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard let apk = Bundle.main.resourceURL?.appendingPathComponent("SIMAI-Companion.apk"),
              FileManager.default.fileExists(atPath: apk.path) else {
            alertText = "未找到内置 APK"
            return
        }
        pendingWebhookRestore = nil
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
                if outcome.succeeded && WebhookStore.load() != nil {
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
                report = await PhoneDiagnosticsCollector.collect(
                    wifiSelected: wifiSelected, wireless: wireless, adbPath: path, expectedSerial: serial)
            } else {
                report = AndroidDiagnosticReport(status: "SKIPPED_ACTIVE_CALL_OR_INSTALL")
            }
            guard let self else { return }
            defer { self.phoneDiagnosticsCollecting = false }
            self.phoneDiagnosticsStatus = "正在打包脱敏诊断 ZIP…"
            let logs = self.logs
            do {
                try await Task.detached(priority: .utility) {
                    try DiagnosticsExporter(logs: logs).export(context: context, to: destination, android: report)
                }.value
                self.phoneDiagnosticsStatus = PhoneDiagnosticsCollector.status(report)
                self.log(.info, .diagnostic, "诊断 ZIP 已在用户选定路径生成（未上传）",
                    details: ["androidEvents": String(report.events.count), "androidStatus": report.collection["status"] ?? "UNKNOWN"])
                self.alertText = "诊断包已生成。\(self.phoneDiagnosticsStatus)。请检查后再发送。"
            } catch {
                self.log(.error, .diagnostic, "导出诊断 ZIP 失败", code: .exportFailed,
                    details: ["errorCode": "\((error as NSError).code)"])
                self.phoneDiagnosticsStatus = "诊断包导出失败"
                self.alertText = "诊断包导出失败，请查看日志。"
            }
        }
    }}
#endif
