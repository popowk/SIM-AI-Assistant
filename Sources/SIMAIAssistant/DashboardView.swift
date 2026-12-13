#if os(macOS)
import SwiftUI
import AppKit
import SIMAICore

struct DashboardView: View {
    @EnvironmentObject private var model: AssistantModel

    @State private var previewExport = false
    @State private var showPhoneDiagnostics = false
    @State private var showCallRecords = false
    @State private var showSMSComposer = false
    @State private var showWiFiPairing = false
    @State private var confirmLogCleanup = false
    @State private var confirmAPKReset = false
    @State private var requestedBlackHoleChannels = 16
    @State private var confirmBlackHoleDownload = false
    @State private var showAdvancedTools = false
    @State private var showWebhookSettings = false
    @State private var showAudioSettings = false
    @State private var showPhoneMaintenance = false
    @State private var showReceptionSettings = false
    @State private var showReceptionRules = false
    @State private var rulesSIMSlot: Int?
    @State private var confirmPreauthorizedCapture = false

    private var callBusy: Bool {
        model.callInProgress
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                callControlPanel
                adbPanel
                if !model.localReceptionEnabled {
                    DisclosureGroup("音频设置", isExpanded: $showAudioSettings) {
                        quickSetupPanel.padding(.top, 8)
                    }
                }
                DisclosureGroup("Webhook", isExpanded: $showWebhookSettings) {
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
            .padding(10)
        }
        .disclosureGroupStyle(CompactDashboardDisclosureStyle())
        .frame(minWidth: 380, idealWidth: 410, minHeight: 520)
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
            Button("确认清空全部日志", role: .destructive) {
                model.cleanOldLogs(days: 0)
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
            }.padding(8).frame(width: 390, height: 480)
        }
        .sheet(isPresented: $showWiFiPairing) {
            DirectWiFiPairingView(discovery: model.wifiDiscovery).environmentObject(model)
        }
        .sheet(isPresented: $showSMSComposer) {
            SMSComposerView().environmentObject(model)
        }
        .sheet(isPresented: $showReceptionRules) {
            ReceptionRulesView(rules: rulesSIMSlot.flatMap { model.simReceptionSettings.rules(slot: $0) } ?? (rulesSIMSlot == nil ? model.receptionRules : ReceptionRules()), simSlot: rulesSIMSlot).environmentObject(model)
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
                Text("v\(model.version)")
                    .font(.headline)
                    .help("Build \(model.buildNumber)")
                    .accessibilityLabel("客户端版本 \(model.version)，Build \(model.buildNumber)")
                Spacer()
                Menu {
                    Button("检查更新") { model.updateApplication(checkOnly: true) }
                        .disabled(callBusy || model.appUpdating || !model.canInstallAppUpdate)
                    if model.availableAppUpdate {
                        Button("安装更新") { model.updateApplication() }
                            .disabled(callBusy || model.appUpdating || !model.canInstallAppUpdate)
                            .help("手动安装 Mac 更新不要求手机在线；来电、通话和 APK 安装期间暂停。")
                    }
                    Button("下载") { NSWorkspace.shared.open(model.downloadSource.releasePage(channel: model.updateChannel)) }
                    Divider()
                    Toggle("国内代理", isOn: Binding(
                        get: { model.downloadSource == .domestic },
                        set: { model.downloadSource = $0 ? .domestic : .official }
                    )).disabled(model.appUpdating || model.localModelDownloading)
                    Toggle("测试版", isOn: Binding(
                        get: { model.updateChannel == .testing },
                        set: { model.updateChannel = $0 ? .testing : .stable }
                    )).disabled(model.appUpdating)
                    Divider()
                    Picker("自动更新", selection: Binding(
                        get: { model.automaticUpdateMode },
                        set: { model.setAutomaticUpdateMode($0) }
                    )) {
                        Text("关闭").tag(AutomaticUpdatePolicy.off)
                        Text("仅检查").tag(AutomaticUpdatePolicy.check)
                        Text("自动安装").tag(AutomaticUpdatePolicy.install)
                    }
                    .disabled(model.appUpdating)
                    .help("断线仍检查版本，可手动安装；后台自动安装仅在手机在线空闲时执行。")
                } label: {
                    Label(model.appUpdating ? "更新中" : (model.availableAppUpdate ? "有更新" : (model.appUpdateStatus == "已是当前发布版本" ? "最新版" : "更新")),
                          systemImage: model.appUpdateStatus == "已是当前发布版本" && !model.appUpdating
                              ? "checkmark.circle" : "arrow.down.circle")
                }.fixedSize().help("更新与下载 · " + model.updateChannel.label + " · " + model.downloadSource.label)
                Button {
                    model.smsSendStatus = ""
                    showSMSComposer = true
                } label: {
                    Image(systemName: "message").help("短信").accessibilityLabel("发送短信")
                }.disabled(callBusy || model.smsSendBusy)
                Button { showCallRecords = true } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }.disabled(callBusy)
                    .help("通话记录")
                    .accessibilityLabel("通话记录")
            }
            if !model.appUpdateStatus.isEmpty && (model.appUpdating || model.appUpdateStatus != "已是当前发布版本") {
                HStack {
                    Text(model.appUpdateVersion.isEmpty ? model.appUpdateStatus :
                         "\(model.appUpdateVersion) · \(model.appUpdateStatus)")
                    Spacer()
                    if model.appUpdating {
                        Button("取消") { model.cancelAppUpdate() }
                    } else {
                        if model.availableAppUpdate {
                            Button("安装") { model.updateApplication() }
                                .disabled(callBusy || !model.canInstallAppUpdate)
                                .help("主动安装 Mac 更新，手机未连接时也可进行")
                        }
                        Button {
                            model.appUpdateStatus = ""
                        } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .help("关闭更新提示")
                            .accessibilityLabel("关闭更新提示")
                    }
                }.font(.caption)
                if model.appUpdating {
                    let current = model.appUpdateDownloadedBytes
                    if let total = model.appUpdateTotalBytes, total > 0 {
                        ProgressView(value: Double(min(current, total)), total: Double(total))
                        Text("已下载并校验 \(ByteCountFormatter.string(fromByteCount: Int64(current), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
    }

    private var callControlPanel: some View {
        panel("电话接待", symbol: "phone.badge.waveform") {
            // 实时电话操作区
            callStateBanner

            Divider()

            Picker("接待模式", selection: Binding(
                get: { model.localReceptionEnabled },
                set: { model.setLocalReceptionEnabled($0) }
            )) {
                Text("GPT").tag(false)
                Text("本地").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("接待模式")
            .disabled(callBusy)
            HStack(spacing: 8) {
                Toggle("自动接听", isOn: Binding(
                    get: { model.autoCallEnabled },
                    set: { model.setAutoCallEnabled($0) }
                ))
                Spacer(minLength: 0)
                Button("接待规则") { rulesSIMSlot = nil; showReceptionRules = true }
                    .disabled(callBusy || model.appUpdating)
                    .help("黑名单、白名单及定时接待")
            }
            if model.phoneSIMCards.count > 1 || model.simReceptionSettings.hasCustomSettings {
                ForEach(0..<2, id: \.self) { slot in
                    HStack {
                        Toggle("SIM \(slot + 1) 自动接待", isOn: Binding(get: { model.simReceptionSettings.enabled(slot: slot) }, set: { _ = model.saveSIMReception(slot, enabled: $0) }))
                        Spacer(minLength: 0)
                        Button("规则") { rulesSIMSlot = slot; showReceptionRules = true }
                    }.disabled(callBusy || model.appUpdating)
                }
            }
            if model.localReceptionEnabled || model.localFallbackEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.localReceptionEnabled ? "静默挂机" : "备用静默挂机")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("静默挂机", selection: $model.silenceHangupSeconds) {
                        Text("关闭").tag(0)
                        ForEach(1...5, id: \.self) { seconds in
                            Text("\(seconds) 秒").tag(seconds)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel(model.localReceptionEnabled ? "静默挂机" : "本地备用静默挂机")
                    .disabled(callBusy)
                    .help("仅自动接听生效；关闭同时禁用 GPT 静默挂机。GPT 启用时固定至少 15 秒。")
                }
            }
            if !model.localReceptionEnabled {
                if model.localFallbackEnabled {
                    LabeledContent("GPT 静默挂机", value: model.silenceHangupSeconds > 0 ? "\(GPTCallerSilenceTracker.minimumSeconds) 秒" : "关闭")
                } else {
                    Toggle("静默挂机（\(GPTCallerSilenceTracker.minimumSeconds) 秒）", isOn: Binding(
                        get: { model.silenceHangupSeconds > 0 },
                        set: { enabled in
                            model.silenceHangupSeconds = GPTCallerSilenceTracker.enabledSetting(enabled, existing: model.silenceHangupSeconds)
                        }
                    ))
                    .disabled(callBusy)
                    .help("首次有效回复后才计时；关闭同时禁用本地静默挂机。")
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                DisclosureGroup((model.localReceptionEnabled || model.localFallbackEnabled) && !model.localSpeechApproved
                                ? "接待设置 · 待审核话术" : "接待设置", isExpanded: $showReceptionSettings) {
                if model.localReceptionEnabled || model.localFallbackEnabled || model.gptCaptureEnabled {
                    localModelControls
                }
                if model.localReceptionEnabled || model.localFallbackEnabled {
                    DisclosureGroup("本地播放话术") {
                        LocalSpeechEditor(phrases: model.localSpeechPhrases)
                        if model.phoneSIMCards.count > 1 || model.simReceptionSettings.hasCustomSettings {
                            ForEach(0..<2, id: \.self) { slot in
                                DisclosureGroup("SIM \(slot + 1) 独立话术") {
                                    LocalSpeechEditor(phrases: model.simReceptionSettings.phrases(slot: slot, inherited: model.localSpeechPhrases), simSlot: slot)
                                }
                            }
                        }
                    }
                }
                if !model.localReceptionEnabled {
                    DisclosureGroup("GPT 接待话术") {
                        TextEditor(text: $model.gptReceptionPrompt).frame(minHeight: 90)
                            .accessibilityLabel("GPT 接待话术")
                        Button("复制话术") { model.copyGPTReceptionPrompt() }
                            .help("复制至剪贴板，需在 ChatGPT 中粘贴。")
                    }
                    Toggle("GPT 失败时使用本地备用接待", isOn: Binding(
                        get: { model.localFallbackEnabled }, set: { model.setLocalFallbackEnabled($0) }))
                        .disabled(callBusy)
                    Toggle("GPT 通话使用本地录音 / 来电者转写", isOn: Binding(
                        get: { model.gptCaptureEnabled }, set: { model.setGPTCaptureEnabled($0) }))
                        .disabled(callBusy)
                }
                if model.localReceptionEnabled {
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
                    HStack(spacing: 8) {
                        Toggle("隔离 GPT 声音", isOn: Binding(
                            get: { model.isolatedChatGPTOutputEnabled },
                            set: { model.setIsolatedChatGPTOutputEnabled($0) }
                        ))
                    }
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
                if !model.localCaptureStatus.isEmpty &&
                    (model.localRecordAudio || model.localSendTranscript || model.callCaptureAwaitingApproval ||
                     model.pendingCaptureFinalizations > 0) {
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
                    Label("ChatGPT Voice", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)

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
                    .font(.caption)
                Spacer()
                if model.liveVoiceActive && showAdvancedTools {
                    Text("下行 \(model.liveVoiceRxFrames) · 上行 \(model.liveVoiceTxFrames)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var localModelControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button("准备模型") {
                    model.downloadLocalModel()
                }
                .disabled(model.localModelDownloading || model.localReceptionPreparing || callBusy)
                .help("校验已有模型，缺少或损坏时下载；下载源跟随更新设置")
                if model.localModelDownloading || model.localReceptionPreparing {
                    ProgressView().controlSize(.small)
                }
            }
            if model.localModelDownloading || model.localReceptionPreparing {
                Text(model.localModelDownloading ? model.localModelStatus : "加载中")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !model.localReceptionReady {
                Text(model.localReceptionStatus)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var callStateBanner: some View {
        if model.livePhoneState == "OFFHOOK" {
            VStack(alignment: .leading, spacing: 6) {
                Label(PhoneSIMCard.activeLabel(cards: model.phoneSIMCards, state: "OFFHOOK").map { "\($0) · 通话中" } ?? "通话中", systemImage: "phone.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                if model.simRoutingSupported && model.confirmedSIMSlot == nil {
                    Text("SIM 未确认或通话冲突，请在手机处理").font(.caption).foregroundStyle(.orange)
                }
                HStack(spacing: 6) {
                    if model.liveVoiceActive || model.liveVoiceStarting {
                        Button("停止接待") { model.stopReceptionForCurrentCall() }
                            .buttonStyle(.bordered)
                    }
                    Button(role: .destructive) {
                        model.hangupCurrentCall()
                    } label: {
                        Label(model.manualTerminationBusy || model.autoHangupBusy ? "结束中" : "挂断", systemImage: "phone.down.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.manualTerminationBusy || model.autoHangupBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else if model.livePhoneState == "RINGING" {
            VStack(alignment: .leading, spacing: 6) {
                Label(PhoneSIMCard.activeLabel(cards: model.phoneSIMCards, state: "RINGING").map { "\($0) · 来电" } ?? "来电", systemImage: "phone.arrow.down.left.fill")
                    .font(.headline).foregroundStyle(.orange)
                if model.simRoutingSupported && model.confirmedSIMSlot == nil {
                    Text("SIM 未确认或来电冲突，请在手机接听").font(.caption).foregroundStyle(.orange)
                }
                if !model.answerCallStatus.isEmpty {
                    Text(model.answerCallStatus).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Button {
                        model.answerIncomingPhoneCall()
                    } label: {
                        Label("接听", systemImage: "phone.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(model.answerCallBusy || model.manualTerminationBusy || (model.simRoutingSupported && model.confirmedSIMSlot == nil))

                    Button(role: .destructive) {
                        model.hangupCurrentCall()
                    } label: {
                        Label(model.manualTerminationBusy ? "结束中" : "拒接", systemImage: "phone.down.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.manualTerminationBusy || model.autoHangupBusy)

                    if model.autoCallEnabled || model.liveVoiceActive || model.liveVoiceStarting {
                        Button("停止接待") { model.stopReceptionForCurrentCall() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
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
        VStack(alignment: .leading, spacing: 12) {
            let have2 = model.audio.devices.contains { $0.displayName.caseInsensitiveCompare("BlackHole 2ch") == .orderedSame }
            let have16 = model.audio.devices.contains { $0.displayName.caseInsensitiveCompare("BlackHole 16ch") == .orderedSame }

            audioDeviceRow("虚拟麦克风 · BlackHole 2ch", channels: 2, installed: have2)
            audioDeviceRow("虚拟扬声器 · BlackHole 16ch", channels: 16, installed: have16)

            Picker("监听设备", selection: $model.selectedVoiceMonitorOutputID) {
                Text("选择耳机或扬声器").tag("")
                ForEach(model.monitorOutputDevices, id: \.id) { device in
                    Text(device.displayName).tag(device.id)
                }
            }
            .disabled(model.aiReplyMonitorEnabled || !model.canPerformPhoneMaintenance)

            HStack {
                Button("麦克风测试") { model.runMicrophoneTest() }
                    .disabled(model.isAudioTestRunning || !model.canPerformPhoneMaintenance)
                Button("刷新设备") { model.refresh() }
                Button("恢复 GPT 音频") {
                    model.restoreAutomaticGPTOutput(forceInput: true, userRequested: true)
                }
                .disabled(!model.canPerformPhoneMaintenance)
                .help("恢复 GPT 输入和输出设备路由")
            }
            if model.probeStatus != "尚未测试" {
                Text(model.probeStatus).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.blackHoleInstallerStatus.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    if model.blackHoleInstallerBusy { ProgressView().controlSize(.small) }
                    Text(model.blackHoleInstallerStatus).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
    }

    private func audioDeviceRow(_ title: String, channels: Int, installed: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            if installed {
                Label("已安装", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("安装") {
                    requestedBlackHoleChannels = channels
                    confirmBlackHoleDownload = true
                }
                .disabled(model.blackHoleInstallerBusy || !model.canPerformPhoneMaintenance)
                .accessibilityLabel("安装 BlackHole \(channels)ch")
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .contain)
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
            if model.useShizukuWiFi && model.wifiCredentials == nil {
                if !model.wifiPairingCode.isEmpty {
                    Text(model.wifiPairingCode).font(.title2.monospaced()).textSelection(.enabled)
                }
                Text(model.wifiPairStatus).font(.caption).foregroundStyle(.secondary)
                if model.wifiTrustImporting {
                    Button("取消配对") { model.cancelDirectWiFiPairing() }
                } else {
                    Button("无线配对") {
                        let candidates = model.wifiDiscovery.candidates
                        if candidates.count == 1, let candidate = candidates.first {
                            model.startDirectWiFiPairing(candidate)
                        } else { showWiFiPairing = true }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canPerformPhoneMaintenance)
                }
            }
            if model.useShizukuWiFi && !model.wifiPingStatus.isEmpty &&
               model.wifiPingStatus != model.liveBridgeStatus &&
               !(model.wifiDirectActive && model.shizukuAudioReady &&
                 model.wifiPingStatus == "手机安全连接成功，正在检测 Shizuku 音频") {
                Text(model.wifiPingStatus).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if model.adbInstalling || model.pendingAPKVerification != nil {
                    ProgressView().controlSize(.small)
                    Text(model.companionActionTitle)
                } else {
                    switch model.companionAction {
                    case .install, .update:
                        Button(model.companionActionTitle) { model.performCompanionAction() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canUseCompanionAction)
                    case .current:
                        EmptyView()
                    case .newer:
                        Label(model.companionActionTitle, systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    case .unknown:
                        EmptyView()
                    }
                }
                if model.adbInstalling || model.pendingAPKVerification != nil || model.companionAction == .install ||
                    model.companionAction == .update || model.companionAction == .newer {
                    Spacer(minLength: 0)
                }
                if model.useShizukuWiFi {
                    Button("测试连接") { model.testWiFiConnection() }
                        .disabled(!model.canPerformPhoneMaintenance || model.wifiPingTesting)
                } else {
                    Button("刷新连接") { model.inspectADB() }
                        .disabled(!model.canPerformPhoneMaintenance || model.adbChecking)
                }
            }
            HStack(spacing: 12) {
                if model.companionAction == .current {
                    Label("APK \(model.installedCompanionVersion)", systemImage: "checkmark.circle")
                        .help("手机与内置 APK 版本一致")
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("手机：\((model.useShizukuWiFi ? model.wifiDirectActive : model.adbWasAuthorized) ? model.installedCompanionVersion : "待连接")")
                        Text("内置：\(model.embeddedAPKVersionLabel)")
                    }
                }
                Spacer()
                if model.companionVersionRequestID != nil {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("正在查询手机 APK 版本")
                } else {
                    Button {
                        model.inspectInstalledCompanionVersion()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("刷新手机 APK 版本")
                    .accessibilityLabel("刷新手机 APK 版本")
                    .disabled(!model.canPerformPhoneMaintenance ||
                              (model.useShizukuWiFi ? !model.wifiDirectActive : !model.adbWasAuthorized))
                }
            }
            .font(.caption)
            let connected = model.useShizukuWiFi ? model.wifiDirectActive : model.adbWasAuthorized
            let permissions = model.companionPermissions
            let answerDenied = model.lastAndroidAnswerPermission == false && model.connectionTransport != "DISCONNECTED"
            let otherPermissionMissing = connected && model.installedCompanionVersion != "未安装" &&
                permissions.hasMissingPermission(wifi: model.useShizukuWiFi)
            if answerDenied || otherPermissionMissing {
                Button {
                    showPhoneMaintenance = true
                } label: {
                    Label(answerDenied ? "系统接听权限未授权" : "部分手机权限未满足",
                          systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.plain)
                .font(.caption).foregroundStyle(.orange)
                .accessibilityHint("展开权限与维护查看详情")
                .help(answerDenied ? "Shizuku 接听能力需单独确认；点击查看权限详情。" : "点击查看权限详情。")
            }
            DisclosureGroup("权限与维护", isExpanded: $showPhoneMaintenance) {
                VStack(alignment: .leading, spacing: 8) {
                    let permissionSummary = model.companionPermissions.summary(wifi: model.useShizukuWiFi)
                    if (model.useShizukuWiFi ? model.wifiDirectActive : model.adbWasAuthorized),
                       model.installedCompanionVersion != "未安装",
                       permissionSummary != "权限检查：全部已确认" {
                        Text(permissionSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(model.embeddedAPKSigningStatus)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if answerDenied {
                        Text("系统接听权限未授权；Shizuku 接听能力需单独确认。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    // The connection row already reports a healthy Wi-Fi
                    // link and audio. Only show pairing progress or failure.
                    if model.useShizukuWiFi && !model.wifiDirectActive &&
                       model.wifiCredentials != nil && !model.wifiPairStatus.isEmpty &&
                       model.wifiPairStatus != model.liveBridgeStatus {
                        Text(model.wifiPairStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    if !model.useShizukuWiFi {
                        Text(model.selectedADBPath.isEmpty ? "ADB：自动搜索" : "ADB：\(model.selectedADBPath)")
                            .font(.caption.monospaced()).lineLimit(1)
                        Toggle("自动识别 USB", isOn: Binding(
                            get: { model.autoADBDetectionEnabled },
                            set: { model.setAutoADBDetectionEnabled($0) }
                        )).disabled(!model.canPerformPhoneMaintenance)
                        Text("ADB \(model.adbTransportHealth) · Shell \(model.adbShellHealth) · 端口 \(model.adbForwardHealth)")
                            .font(.caption).foregroundStyle(.secondary)
                        if !model.adbBridgeHealthDetail.isEmpty {
                            Text(model.adbBridgeHealthDetail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if !model.useShizukuWiFi {
                            Menu("ADB 工具") {
                                Button("选择 ADB") { model.selectADB() }
                                if !model.selectedADBPath.isEmpty {
                                    Button("恢复自动搜索") { model.resetADBSelection() }
                                }
                                Button("重启 ADB") { model.restartADB() }
                                Button("诊断连接") { model.inspectBridgeHealth() }
                                    .disabled(model.adbBridgeHealthChecking)
                            }.fixedSize()
                        }
                        HStack(spacing: 6) {
                            if model.useShizukuWiFi {
                                if model.wifiCredentials == nil {
                                    Button("ADB 导入信任") { model.importWiFiTrustIfNeeded() }
                                } else {
                                    Button("重新配对") { model.reestablishWiFiTrust() }
                                }
                            } else {
                                Button("手机权限") { model.openPhonePermissionSettings() }
                                Button("打开 Shizuku") { model.launchShizukuOnPhone() }
                                    .disabled(model.shizukuLaunching)
                            }
                        }
                        if !model.useShizukuWiFi {
                            Button("卸载并重装 APK", role: .destructive) { confirmAPKReset = true }
                                .disabled(!model.embeddedAPKAvailable)
                        }
                    }.disabled(!model.canPerformPhoneMaintenance)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("导出诊断") { previewExport = true }
                    .disabled(model.phoneDiagnosticsCollecting)
                Button("目录") { model.openLogFolder() }.help("打开日志目录")
                Button("手机日志") { showPhoneDiagnostics = true; model.readPhoneDiagnostics() }
                    .disabled(model.phoneDiagnosticsCollecting || model.liveVoiceActive || model.liveVoiceStarting)
                Spacer()
            }
            HStack {
                Toggle("自动清理（7 天）", isOn: $model.autoLogCleanupEnabled)
                    .toggleStyle(.checkbox)
                    .help("仅清理 Mac 应用旧日志；关闭后仍保留原有日志容量和最长保留期限保护。")
                Spacer()
                Button("清空全部日志", role: .destructive) {
                    if model.prepareLogCleanup(days: 0) { confirmLogCleanup = true }
                }.disabled(model.phoneDiagnosticsCollecting)
            }
            if model.phoneDiagnosticsCollecting {
                Text(model.phoneDiagnosticsStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
    }

    private func panel<Content: View>(_ title: String, symbol: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

// Keep disclosure headings and expanded content on separate full-width rows.
private struct CompactDashboardDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "已展开" : "已折叠")
            if configuration.isExpanded {
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LocalSpeechEditor: View {
    @EnvironmentObject private var model: AssistantModel
    @State private var draft: [String: String]

    private let simSlot: Int?

    init(phrases: [String: String], simSlot: Int? = nil) {
        self.simSlot = simSlot
        _draft = State(initialValue: phrases)
    }

    private var savedPhrases: [String: String] {
        simSlot.map { model.simReceptionSettings.phrases(slot: $0, inherited: model.localSpeechPhrases) } ?? model.localSpeechPhrases
    }
    private var validDraft: [String: String]? { LocalSpeechPhrases.validated(draft) }
    private var changed: Bool { draft != savedPhrases }
    private var canRevoke: Bool { simSlot == nil && model.localSpeechApproved && !changed }

    private func title(_ reply: LocalReceptionPolicy.Reply) -> String {
        switch reply {
        case .greeting: return "开场"
        case .purpose: return "询问来意"
        case .delivery: return "快递 / 外卖"
        case .business: return "业务咨询"
        case .callback: return "请求回电"
        case .noted: return "确认事项"
        case .repeatPlease: return "未听清"
        case .goodbye: return "结束"
        case .noSensitive: return "敏感信息提醒"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(LocalSpeechPhrases.editable, id: \.rawValue) { reply in
                HStack(spacing: 6) {
                    Text(title(reply)).frame(width: 68, alignment: .leading)
                    TextField(reply.text, text: Binding(
                        get: { draft[reply.rawValue] ?? reply.text },
                        set: { draft[reply.rawValue] = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(title(reply) + "话术")
                    .disabled(!model.canSaveLocalSpeech)
                }
            }
            HStack(alignment: .top, spacing: 6) {
                Text(title(.noSensitive)).frame(width: 68, alignment: .leading)
                Text(LocalReceptionPolicy.Reply.noSensitive.text)
                    .font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if validDraft == nil {
                Text("每条话术最多 \(LocalSpeechPhrases.maxLength) 字，不含换行。")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 6) {
                Button(canRevoke ? "撤回授权" : "保存并授权播报") {
                    if canRevoke {
                        model.revokeLocalSpeechApproval()
                    } else {
                        let saved = simSlot.map { model.saveSIMSpeech(slot: $0, draft: draft) } ?? model.saveLocalSpeech(draft)
                        if saved { draft = savedPhrases }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!model.canSaveLocalSpeech || (!canRevoke && validDraft == nil))
                if changed {
                    Button("取消修改") { draft = savedPhrases }
                }
                if let slot = simSlot, model.simReceptionSettings.approvedSpeech[slot] != nil {
                    Button("恢复共用") { if model.saveSIMSpeech(slot: slot, draft: nil) { draft = savedPhrases } }
                        .disabled(!model.canSaveLocalSpeech)
                }
            }
        }
        .padding(.top, 2)
    }
}

private struct ExportPreviewView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("脱敏诊断包预览").font(.title3.bold())
            Text("包含本机及已授权手机的脱敏运行日志；不含录音、号码、短信或凭据。")
                .font(.caption).foregroundStyle(.secondary)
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
        .padding(12)
        .frame(width: 390, height: 500)
    }
}
#endif
