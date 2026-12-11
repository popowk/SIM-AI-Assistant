#if os(macOS)
import Foundation
import AppKit
import AVFoundation
import SIMAICore

@MainActor
extension AssistantModel {
    /// Download the vendor's unmodified .pkg after user confirmation.
    /// The macOS Installer—not this application—requests administrator
    /// approval. No silent installation or privileged shell command.
    func openOfficialBlackHoleInstaller(channels: Int) {
        guard !blackHoleInstallerBusy, canPerformPhoneMaintenance, channels == 2 || channels == 16 else { return }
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
                    self.nextBlackHoleInstallCheck = 0
                    self.blackHoleInstallCheckDeadline = ProcessInfo.processInfo.systemUptime + 600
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

    func refreshPendingBlackHoleInstall() {
        guard let channels = pendingBlackHoleInstallChannels else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now < blackHoleInstallCheckDeadline else {
            pendingBlackHoleInstallChannels = nil
            blackHoleInstallerStatus = "自动检测已结束；安装完成后可刷新设备"
            return
        }
        guard canPerformPhoneMaintenance, now >= nextBlackHoleInstallCheck else { return }
        nextBlackHoleInstallCheck = now + 5
        let snapshot = audioInspector.inspect()
        guard snapshot.devices.contains(where: {
            $0.displayName.caseInsensitiveCompare("BlackHole \(channels)ch") == .orderedSame
        }) else { return }
        pendingBlackHoleInstallChannels = nil
        applyAudioSnapshot(snapshot)
        blackHoleInstallerStatus = "BlackHole \(channels)ch 已被 macOS 识别，可直接使用自动声音路由"
        log(.info, .audio, "已检测到新安装的虚拟音频设备",
            details: ["channels": "\(channels)"])
    }

    func refresh() {
        applyAudioSnapshot(audioInspector.inspect())
    }

    private func applyAudioSnapshot(_ observed: AudioSnapshot) {
        let oldPermission = audio.microphonePermission
        let snapshot = observed.preservingProbe(from: audio)
        if audio.lastProbePeak != nil && snapshot.lastProbePeak == nil {
            probeStatus = "输入设备或权限已变化，请重新测试"
        }
        let candidates = AudioInspector.monitorOutputs(from: snapshot)
        if audio != snapshot { audio = snapshot }
        if monitorOutputDevices != candidates { monitorOutputDevices = candidates }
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
        let recommended = AudioInspector.recommendedMonitorOutput(
            from: candidates, previousID: selectedVoiceMonitorOutputID
        ) ?? ""
        if recommended != selectedVoiceMonitorOutputID {
            monitorSelectionIsAutomatic = true
            selectedVoiceMonitorOutputID = recommended
            monitorSelectionIsAutomatic = false
            if !recommended.isEmpty {
                log(.info, .audio, "已自动恢复有效的 Mac 通话监听设备",
                    details: ["selection": "PHYSICAL_OUTPUT_UID_OR_FALLBACK"])
            }
        }
        if oldPermission != audio.microphonePermission && audio.microphonePermission == "已拒绝" {
            log(.warn, .audio, "麦克风权限被拒绝", code: .microphoneDenied)
        }
    }

    func runMicrophoneTest() {
        guard !isAudioTestRunning, canPerformPhoneMaintenance else { return }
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

    func handleMicDenied() {
        probeStatus = "麦克风权限未授权"
        var snapshot = audio
        snapshot.microphonePermission = AudioInspector.microphonePermission()
        snapshot.lastProbePeak = nil
        if snapshot != audio { audio = snapshot }
        log(.error, .audio, "用户未授权麦克风输入测试", code: .microphoneDenied)
    }

    private func startProbe() {
        guard !isAudioTestRunning, canPerformPhoneMaintenance else { return }
        isAudioTestRunning = true
        refresh()
        let testedInput = audio.devices.first(where: { $0.isDefaultInput })
        probeStatus = "测量中（1.5 秒，不录音）"
        log(.info, .audio, "用户发起麦克风电平测试（不会保存音频）")
        microphoneProbe.run { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isAudioTestRunning = false
                switch result {
                case .success(let value):
                    self.refresh()
                    guard let testedInput,
                          self.audio.microphonePermission == "已授权",
                          self.audio.devices.first(where: { $0.isDefaultInput }) == testedInput else {
                        self.probeStatus = "输入设备或权限已变化，请重新测试"
                        return
                    }
                    self.audio.lastProbePeak = value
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
}
#endif
