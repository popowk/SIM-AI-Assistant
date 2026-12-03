#if os(macOS)
import SwiftUI
import AppKit
import SIMAICore

struct DashboardView: View {
    @EnvironmentObject private var model: AssistantModel

    @State private var previewExport = false
    @State private var cleanupDays = 0
    @State private var showPhoneDiagnostics = false
    @State private var showCallRecords = false
    @State private var confirmLogCleanup = false
    @State private var confirmAPKReset = false
    @State private var requestedBlackHoleChannels = 16
    @State private var confirmBlackHoleDownload = false
    @State private var showAdvancedTools = false
    @State private var showWebhookSettings = false
    @State private var showAudioSettings = false
    @State private var showPhoneMaintenance = false
    @State private var showReceptionSettings = false
    @State private var confirmPreauthorizedCapture = false

    private var callBusy: Bool {
        model.liveVoiceActive || model.liveVoiceStarting ||
        model.livePhoneState == "RINGING" || model.livePhoneState == "OFFHOOK"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                adbPanel
                callControlPanel
                if !model.localReceptionEnabled {
                    DisclosureGroup("音频设置", isExpanded: $showAudioSettings) {
                        quickSetupPanel.padding(.top, 8)
                    }
                }
                DisclosureGroup("Webhook 配置", isExpanded: $showWebhookSettings) {
                    WebhookSettingsView()
                        .padding(.top, 8)
                }
                .font(.subheadline)
                DisclosureGroup("日志与诊断", isExpanded: $showAdvancedTools) {
                    diagnosticPanel
                        .padding(.top, 8)
                }
                .font(.subheadline)
            }
            .padding(22)
        }
        .frame(minWidth: 720, minHeight: 560)
        .confirmationDialog("下载官方 BlackHole 安装包？", isPresented: $confirmBlackHoleDownload,
                            titleVisibility: .visible) {
            Button("确认下载并打开安装包（\(requestedBlackHoleChannels)ch）") {
                model.openOfficialBlackHoleInstaller(channels: requestedBlackHoleChannels)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从 Existential Audio 官方 GitHub Releases 下载 BlackHole \(requestedBlackHoleChannels)ch 安装包至 Downloads 目录并自动运行安装器。")
        }
        .confirmationDialog("确定清空旧版数据并重新安装？", isPresented: $confirmAPKReset,
                            titleVisibility: .visible) {
            Button("确认卸载并重新安装", role: .destructive) {
                model.reinstallAndroidCompanionAfterConfirmation()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("仅针对 SIM AI Companion。此操作会通过 ADB 卸载 APK（清除应用私有数据和权限）并重装。重装后请在手机上确认系统授权。")
        }
        .confirmationDialog("确认清理应用日志？", isPresented: $confirmLogCleanup, titleVisibility: .visible) {
            Button(cleanupDays == 0 ? "确认清空全部日志" : "确认清理旧日志", role: .destructive) {
                model.cleanOldLogs(days: cleanupDays)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.cleanupPreviewText)
        }
        .confirmationDialog("开启预先授权的自动录音 / 转发？", isPresented: $confirmPreauthorizedCapture, titleVisibility: .visible) {
            Button("确认已取得必要授权") { model.setPreauthorizedCallCapture(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅用于你有权录音和转发、且已完成必要告知或授权的通话。启用后自动接待无需逐通确认，录音保存在本机，文字按设置发送到已配置的机器人群。对方要求停止时仍会停止。")
        }
        .sheet(isPresented: $showPhoneDiagnostics) {
            VStack(alignment: .leading, spacing: 12) {
                Text("手机端诊断日志").font(.headline)
                Text(model.phoneDiagnosticsStatus).font(.caption)
                ScrollView {
                    Text(model.phoneDiagnosticsPreview).font(.caption.monospaced())
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("重新读取") { model.readPhoneDiagnostics() }.disabled(model.phoneDiagnosticsCollecting)
                    Spacer()
                    Button("关闭") { showPhoneDiagnostics = false }
                }
            }.padding(20).frame(width: 680, height: 480)
        }
        .sheet(isPresented: $showCallRecords) {
            CallRecordingsView()
                .environmentObject(model)
        }
        .sheet(isPresented: $previewExport) {
            ExportPreviewView()
                .environmentObject(model)
        }
        .alert("运行提示", isPresented: Binding(
            get: { model.alertText != nil },
            set: { if !$0 { model.alertText = nil } }
        )) {
            Button("确定", role: .cancel) { model.alertText = nil }
        } message: {
            Text(model.alertText ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SIM AI Assistant").font(.title2.bold())
                Text("v\(model.version) (Build \(model.buildNumber))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.appUpdating ? "更新中…" : "检查更新") { model.updateApplication() }
                    .disabled(callBusy || model.appUpdating || !model.canInstallAppUpdate)
                Button { showCallRecords = true } label: {
                    Label("通话记录", systemImage: "clock.arrow.circlepath")
                }.disabled(callBusy)
            }
            if !model.appUpdateStatus.isEmpty {
                HStack {
                    Text(model.appUpdateVersion.isEmpty ? model.appUpdateStatus :
                         "目标版本：\(model.appUpdateVersion) · \(model.appUpdateStatus)")
                    Spacer()
                    if model.appUpdating {
                        Button("取消") { model.cancelAppUpdate() }
                    }
                }.font(.caption)
                if let total = model.appUpdateTotalBytes {
                    let current = model.appUpdateDownloadedBytes
                    if total > 0 {
                        ProgressView(value: Double(min(current, total)), total: Double(total))
                        Text("已下载并校验 \(ByteCountFormatter.string(fromByteCount: Int64(current), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("无需下载新的内容文件").font(.caption).foregroundStyle(.secondary)
                    }
                } else if model.appUpdating {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private var callControlPanel: some View {
        panel("电话接待", symbol: "phone.badge.waveform") {
            // 实时电话操作区
            callStateBanner

            Divider()

            // 自动值守选项
            VStack(alignment: .leading, spacing: 10) {
                Toggle("自动接听", isOn: Binding(
                    get: { model.autoCallEnabled },
                    set: { model.setAutoCallEnabled($0) }
                ))
                Toggle("本地接待", isOn: Binding(
                    get: { model.localReceptionEnabled },
                    set: { model.setLocalReceptionEnabled($0) }
                ))
                .disabled(callBusy)
                Picker("静默挂机", selection: $model.silenceHangupSeconds) {
                    Text("关闭").tag(0)
                    ForEach(1...5, id: \.self) { seconds in
                        Text("\(seconds) 秒").tag(seconds)
                    }
                }.pickerStyle(.segmented)
                    .disabled(callBusy)
                    .help("仅自动接听生效。本地接待使用所选秒数；GPT 接待首次有效回复后才计时，至少连续静默 15 秒。关闭对两种接待均生效。")
                if !model.localReceptionEnabled && model.silenceHangupSeconds > 0 {
                    Text("GPT：首次有效回复后，双向静默至少 15 秒才挂机")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup((model.localReceptionEnabled || model.localFallbackEnabled) && !model.localSpeechApproved
                                ? "接待设置 · 待审核话术" : "接待设置", isExpanded: $showReceptionSettings) {
                if model.localReceptionEnabled || model.localFallbackEnabled || model.gptCaptureEnabled {
                    HStack {
                        Button(model.localModelDownloading || model.localReceptionPreparing ? "准备中…" :
                               model.localReceptionReady ? "重新准备模型" : "准备本地模型") {
                            if LocalModelStore.filesPresent {
                                model.prepareLocalReception()
                            } else {
                                model.downloadLocalModel()
                            }
                        }.disabled(model.localModelDownloading || model.localReceptionPreparing || callBusy)
                        Menu("更多") {
                            Button("重新下载并校验模型") { model.downloadLocalModel() }
                        }.disabled(model.localModelDownloading || model.localReceptionPreparing || callBusy)
                    }
                    Text(model.localModelDownloading ? model.localModelStatus : model.localReceptionStatus).font(.caption)
                }
                if model.localReceptionEnabled || model.localFallbackEnabled {
                    DisclosureGroup("审核本地自动播放话术") {
                        Text(model.localSpeechReview).font(.caption).textSelection(.enabled)
                        Button(model.localSpeechApproved ? "撤回全部本地话术授权" : "确认以上全部话术，允许本地自动播报") {
                            if model.localSpeechApproved { model.revokeLocalSpeechApproval() } else { model.approveLocalSpeech() }
                        }.disabled(callBusy)
                        Text(model.localSpeechApproved ? "已审核；修改话术后需重新确认" : "未审核；禁止本地接听及自动接管").font(.caption)
                    }
                }
                if !model.localReceptionEnabled {
                    DisclosureGroup("GPT 接待话术") {
                        TextEditor(text: $model.gptReceptionPrompt).frame(minHeight: 90)
                        Button("复制话术至剪贴板") { model.copyGPTReceptionPrompt() }
                        Text("修改后需复制到 ChatGPT。").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("GPT 失败时使用本地备用接待", isOn: Binding(
                        get: { model.localFallbackEnabled }, set: { model.setLocalFallbackEnabled($0) }))
                        .disabled(callBusy)
                    Toggle("GPT 通话使用本地录音 / 来电者转写", isOn: Binding(
                        get: { model.gptCaptureEnabled }, set: { model.setGPTCaptureEnabled($0) }))
                        .disabled(callBusy)
                }
                if model.localReceptionEnabled {
                    TextField("本地接待开场话术", text: $model.localGreeting).disabled(callBusy)
                    TextField("本地接待结束话术", text: $model.localGoodbye).disabled(callBusy)
                    Text("修改后重新准备并审核话术。").font(.caption).foregroundStyle(.secondary)
                    if !model.localReceptionText.isEmpty {
                        Text("本次通话识别（仅本机）").font(.caption.bold())
                        Text(model.localReceptionText.joined(separator: "\n"))
                            .font(.caption).textSelection(.enabled)
                    }
                } else {
                Toggle("自动配置 GPT 音频", isOn: Binding(
                    get: { model.automaticGPTOutputEnabled },
                    set: { model.setAutomaticGPTOutputEnabled($0) }
                ))
                Toggle("内嵌 ChatGPT Voice", isOn: Binding(
                    get: { model.useEmbeddedVoiceBrowser },
                    set: { model.setEmbeddedVoiceBrowserEnabled($0) }
                ))
                if model.useEmbeddedVoiceBrowser {
                    HStack(spacing: 16) {
                        Toggle("始终允许麦克风", isOn: Binding(
                            get: { model.embeddedVoiceBrowser.alwaysAllowOfficialMicrophone },
                            set: { model.embeddedVoiceBrowser.setAlwaysAllowOfficialMicrophone($0) }
                        ))
                        Toggle("隔离 GPT 声音", isOn: Binding(
                            get: { model.isolatedChatGPTOutputEnabled },
                            set: { model.setIsolatedChatGPTOutputEnabled($0) }
                        ))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
                }
                }
                }
                if model.localReceptionEnabled || model.localFallbackEnabled || model.gptCaptureEnabled {
                    Toggle("保存本地双向录音", isOn: $model.localRecordAudio).disabled(callBusy)
                    Toggle("挂断后推送文字", isOn: $model.localSendTranscript).disabled(callBusy)
                }
                if (model.localReceptionEnabled || model.localFallbackEnabled || model.gptCaptureEnabled) &&
                    (model.localRecordAudio || model.localSendTranscript) {
                    Toggle("预先授权后自动录音 / 转发", isOn: Binding(
                        get: { model.preauthorizedCallCapture },
                        set: { enabled in
                            if enabled { confirmPreauthorizedCapture = true }
                            else { model.setPreauthorizedCallCapture(false) }
                        }
                    ))
                    .disabled(!model.preauthorizedCallCapture && (model.liveVoiceActive || model.liveVoiceStarting ||
                        model.livePhoneState == "RINGING" || model.livePhoneState == "OFFHOOK"))
                }
                }

                if model.liveVoiceActive && model.callCaptureAwaitingApproval {
                    Button(model.callCaptureApproved ? "停止录音 / 转发" : "确认本次录音 / 转写已获授权") {
                        model.setCurrentCallCaptureApproval(!model.callCaptureApproved)
                    }
                }
                if model.localRecordAudio || model.localSendTranscript || model.callCaptureAwaitingApproval {
                    Text(model.localCaptureStatus).font(.caption).foregroundStyle(.secondary)
                }

            Divider()

            // 快捷控制按钮组
            if !model.localReceptionEnabled {
            HStack(spacing: 12) {
                Button {
                    model.setEmbeddedVoiceBrowserEnabled(true)
                    model.showEmbeddedVoiceWindow(activate: true)
                } label: {
                    Label("打开 ChatGPT Voice", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)

                if model.useEmbeddedVoiceBrowser && !callBusy {
                    Menu("更多") {
                        Button("测试 Voice") { model.tryStartEmbeddedVoice() }
                    }
                }

                if !callBusy && (model.voiceSessionPrepared || model.aiReplyToPhoneEnabled) {
                    Button("停止值守会话") {
                        model.setVoiceSessionPrepared(false)
                        model.stopGPTTwoWayPhoneBridge()
                    }
                    .buttonStyle(.bordered)
                }
            }

            }

            // 状态详情
            HStack {
                Text(model.autoCallStatus)
                    .font(.caption.weight(.medium))
                Spacer()
                if model.liveVoiceActive && showAdvancedTools {
                    Text("下行 \(model.liveVoiceRxFrames) · 上行 \(model.liveVoiceTxFrames)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var callStateBanner: some View {
        if model.livePhoneState == "OFFHOOK" {
            HStack {
                Label("通话中", systemImage: "phone.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Spacer()
                if model.liveVoiceActive || model.liveVoiceStarting {
                    Button("停止接待") {
                        model.stopReceptionForCurrentCall()
                    }
                    .buttonStyle(.bordered)
                }
                Button(role: .destructive) {
                    model.hangupCurrentCall()
                } label: {
                    Label("挂断电话", systemImage: "phone.down.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding(12)
            .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else if model.livePhoneState == "RINGING" {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("来电响铃中", systemImage: "phone.arrow.down.left.fill")
                        .font(.headline).foregroundStyle(.orange)
                    if !model.answerCallStatus.isEmpty {
                        Text(model.answerCallStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.autoCallEnabled || model.liveVoiceActive || model.liveVoiceStarting {
                    Button("停止接待") { model.stopReceptionForCurrentCall() }
                        .buttonStyle(.bordered)
                }
                Button {
                    model.answerIncomingPhoneCall()
                } label: {
                    Label("接听电话", systemImage: "phone.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(model.answerCallBusy)

                Button(role: .destructive) {
                    model.hangupCurrentCall()
                } label: {
                    Label("挂断 / 拒接", systemImage: "phone.down.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding(12)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else {
            HStack {
                Label(model.livePhoneState == "IDLE" ? "待机" : "电话状态未同步", systemImage: model.livePhoneState == "IDLE" ? "phone.badge.checkmark" : "phone.badge.exclamationmark")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.liveVoiceActive || model.liveVoiceStarting {
                    Button("停止接待") { model.stopReceptionForCurrentCall() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - 设备与基础配置
    private var quickSetupPanel: some View {
        panel("音频设备与基础配置", symbol: "speaker.wave.2") {
            let have2 = model.audio.devices.contains { $0.displayName.caseInsensitiveCompare("BlackHole 2ch") == .orderedSame }
            let have16 = model.audio.devices.contains { $0.displayName.caseInsensitiveCompare("BlackHole 16ch") == .orderedSame }

            HStack(spacing: 24) {
                Label("虚拟麦克风 2ch：\(have2 ? "正常" : "缺失")",
                      systemImage: have2 ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(have2 ? .green : .orange)
                Label("虚拟扬声器 16ch：\(have16 ? "正常" : "缺失")",
                      systemImage: have16 ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(have16 ? .green : .orange)
                Spacer()
                if !have2 {
                    Button("安装 2ch") {
                        requestedBlackHoleChannels = 2
                        confirmBlackHoleDownload = true
                    }
                    .buttonStyle(.bordered)
                }
                if !have16 {
                    Button("安装 16ch") {
                        requestedBlackHoleChannels = 16
                        confirmBlackHoleDownload = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .font(.caption)

            Picker("Mac 监听耳机 / 扬声器", selection: $model.selectedVoiceMonitorOutputID) {
                Text("请选择真实耳机或扬声器").tag("")
                ForEach(model.audio.devices.filter {
                    !$0.displayName.localizedCaseInsensitiveContains("BlackHole") &&
                    !$0.displayName.localizedCaseInsensitiveContains("aggregate") &&
                    !$0.displayName.localizedCaseInsensitiveContains("multi-output")
                }, id: \.id) { device in
                    Text(device.displayName).tag(device.id)
                }
            }
            .disabled(model.aiReplyMonitorEnabled)

            HStack(spacing: 12) {
                Button("刷新音频设备") { model.refresh() }

                Button("麦克风测试") {
                    model.runMicrophoneTest()
                }
                .disabled(model.isAudioTestRunning)
            }
            .buttonStyle(.bordered)


        }
    }

    // MARK: - 手机连接与高级维护 (Wi-Fi 局域网直连 + ADB)
    private var adbPanel: some View {
        panel("手机连接", symbol: "network") {
            Picker("连接方式", selection: Binding(get: { model.useShizukuWiFi }, set: { model.selectPhoneTransport($0) })) {
                Text("USB ADB").tag(false)
                Text("Shizuku Wi-Fi").tag(true)
            }.pickerStyle(.segmented)
                .disabled(!model.canPerformPhoneMaintenance)

            Text(model.liveBridgeStatus).font(.callout)
            if model.useShizukuWiFi && (!model.wifiDirectActive || !model.shizukuAudioReady || !model.isShizukuReady) {
                if model.wifiPairStatus != model.liveBridgeStatus {
                    Text(model.wifiPairStatus).font(.caption).foregroundStyle(.secondary)
                }
                if !model.wifiPingStatus.isEmpty && model.wifiPingStatus != model.liveBridgeStatus {
                    Text(model.wifiPingStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(model.companionActionTitle) { model.performCompanionAction() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canUseCompanionAction)
                if model.useShizukuWiFi {
                    Button("测试连接") { model.testWiFiConnection() }.disabled(!model.canPerformPhoneMaintenance || model.wifiPingTesting)
                } else {
                    Button("刷新连接") { model.inspectADB() }.disabled(!model.canPerformPhoneMaintenance || model.adbChecking)
                }
                Spacer()
            }
            HStack(spacing: 12) {
                Text("客户端：\((model.useShizukuWiFi ? model.wifiDirectActive : model.adbWasAuthorized) ? model.installedCompanionVersion : "待连接")")
                Text("最新可安装（内置）：\(model.embeddedAPKVersionLabel)")
                Spacer()
                Button {
                    model.inspectInstalledCompanionVersion()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新手机已安装 APK 版本")
                .accessibilityLabel("刷新手机 APK 版本")
                .disabled(!model.canPerformPhoneMaintenance || model.companionVersionRequestID != nil ||
                          (model.useShizukuWiFi ? !model.wifiDirectActive : !model.adbWasAuthorized))
            }
            .font(.caption).foregroundStyle(.secondary)
            if model.lastAndroidAnswerPermission == false && model.connectionTransport != "DISCONNECTED" {
                Text("手机系统接听权限未授权；Shizuku 接听能力需单独确认")
                    .font(.caption).foregroundStyle(.orange)
            }
            if (model.useShizukuWiFi ? model.wifiDirectActive : model.adbWasAuthorized),
               model.installedCompanionVersion != "未安装" {
                Text(model.companionPermissions.summary(wifi: model.useShizukuWiFi))
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("高级维护", isExpanded: $showPhoneMaintenance) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.useShizukuWiFi ? "无线覆盖更新" : "USB 安装或更新")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Shizuku Wi-Fi 更新不需要电脑端无线 ADB；需要手机 Shizuku 已启动、已授权且安全 TLS 连接就绪。")
                    if !model.useShizukuWiFi {
                        Text(model.selectedADBPath.isEmpty ? "ADB：自动搜索" : "ADB：\(model.selectedADBPath)")
                            .font(.caption.monospaced()).lineLimit(1)
                        HStack {
                            Menu("ADB 工具") {
                                Button("选择 adb") { model.selectADB() }
                                if !model.selectedADBPath.isEmpty {
                                    Button("恢复自动") { model.resetADBSelection() }
                                }
                                Button("重启 ADB") { model.restartADB() }
                                Button("诊断连接") { model.inspectBridgeHealth() }
                                    .disabled(model.adbBridgeHealthChecking)
                            }
                            Button("手机权限") { model.openPhonePermissionSettings() }
                            Button(model.shizukuLaunching ? "打开中…" : "打开 Shizuku") { model.launchShizukuOnPhone() }
                                .disabled(model.shizukuLaunching)
                        }.disabled(!model.canPerformPhoneMaintenance)
                        Toggle("自动识别 USB", isOn: Binding(
                            get: { model.autoADBDetectionEnabled },
                            set: { model.setAutoADBDetectionEnabled($0) }
                        )).disabled(!model.canPerformPhoneMaintenance)
                        Text("ADB \(model.adbTransportHealth) · Shell \(model.adbShellHealth) · 端口 \(model.adbForwardHealth)")
                            .font(.caption).foregroundStyle(.secondary)
                        if !model.adbBridgeHealthDetail.isEmpty {
                            Text(model.adbBridgeHealthDetail).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("重新建立信任") { model.reestablishWiFiTrust() }
                            .disabled(!model.canPerformPhoneMaintenance)
                    }
                    Menu("维护工具") {
                        Button("恢复系统声音") {
                            model.restoreAutomaticGPTOutput(forceInput: true, userRequested: true)
                        }.disabled(!model.canPerformPhoneMaintenance)
                        if !model.useShizukuWiFi {
                            Button("卸载并重装 APK", role: .destructive) { confirmAPKReset = true }
                                .disabled(!model.canPerformPhoneMaintenance || !model.embeddedAPKAvailable)
                        }
                    }
                    if !model.shizukuStatusMessage.isEmpty {
                        Text(model.shizukuStatusMessage).font(.caption)
                    }
                }.padding(.top, 6)
            }
            if !model.apkInstallStatus.isEmpty {
                Text(model.apkInstallStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 诊断中心
    private var diagnosticPanel: some View {
        panel("诊断中心", symbol: "waveform.path.ecg.rectangle") {
            HStack {
                Button("导出诊断") { previewExport = true }
                    .disabled(model.phoneDiagnosticsCollecting)
                Menu("日志工具") {
                    Button("日志目录") { model.openLogFolder() }
                    Button("手机日志") { showPhoneDiagnostics = true; model.readPhoneDiagnostics() }
                        .disabled(model.phoneDiagnosticsCollecting || model.liveVoiceActive || model.liveVoiceStarting)
                }
                Spacer()
            }

            Text(model.phoneDiagnosticsStatus).font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker("清理范围", selection: $cleanupDays) {
                    Text("全部日志").tag(0)
                    Text("保留最近 1 天").tag(1)
                    Text("保留最近 7 天").tag(7)
                    Text("保留最近 14 天").tag(14)
                }
                .frame(width: 160)
                Button(cleanupDays == 0 ? "清空全部日志" : "清理旧日志") {
                    if model.prepareLogCleanup(days: cleanupDays) {
                        confirmLogCleanup = true
                    }
                }.disabled(model.phoneDiagnosticsCollecting)

            }
        }
    }

    private func panel<Content: View>(_ title: String, symbol: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct ExportPreviewView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("脱敏诊断包预览").font(.title3.bold())
            Text("同时读取已授权手机的专用日志及电源、屏幕和休眠状态；断开时仍可导出，并注明读取失败。不包含录音、号码、短信或凭据。")
                .foregroundStyle(.secondary)
            Text("app-info.json · system-info.json · audio-devices.json · events.jsonl · errors.log · reproduce.txt · android-diagnostics.json")
                .font(.caption.monospaced()).textSelection(.enabled)
            Text("近几条日志预览").font(.subheadline.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(model.events.prefix(8)) { item in
                        Text("\(item.level.rawValue) · \(item.code ?? item.module.rawValue) · \(item.message)")
                            .font(.caption.monospaced())
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 135)
            Text("可选：补充复现步骤")
                .font(.subheadline.bold())
            TextEditor(text: $model.reproductionNotes)
                .font(.body).frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.3)))
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("确认并保存 ZIP") {
                    dismiss()
                    DispatchQueue.main.async { model.exportDiagnostics() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 600, height: 500)
    }
}
#endif
