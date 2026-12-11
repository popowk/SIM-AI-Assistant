#if os(macOS)
import AppKit
import Foundation
import SIMAICore

/// Coordinates signed incremental app updates and idle-time backup retention.
/// Downloading, hashing, signature verification and bundle replacement remain
/// implemented by IncrementalAppUpdater; backup retirement remains isolated.
@MainActor
extension AssistantModel {
    var canInstallAppUpdate: Bool {
        !adbInstalling && pendingAPKVerification == nil && !manualTerminationBusy && !autoHangupBusy && !smsSendBusy && !answerCallBusy && !liveVoiceActive && !liveVoiceStarting &&
        !localModelDownloading && !phoneDiagnosticsCollecting && !webhookSyncBusy &&
        !wifiTrustImporting && !shizukuLaunching && !incomingVoicePending && !incomingPreflightRunning &&
        pendingCaptureFinalizations == 0 && !recordingRecoveryBusy &&
        !webhookDrainBusy && !healthAlertBusy && !updateBackupMaintenanceBusy && !recordingMaintenanceBusy &&
        livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
    }

    func cancelAppUpdateForCall() {
        guard appUpdating, let task = appUpdateTask, !task.isCancelled else { return }
        appUpdateStatus = "来电优先，已取消更新准备"
        task.cancel()
    }

    func cancelAppUpdate() {
        guard appUpdating, let task = appUpdateTask, !task.isCancelled else { return }
        appUpdateStatus = "已取消更新准备"
        task.cancel()
    }

    private var phoneConnectedForAppUpdate: Bool {
        useShizukuWiFi ? wifiDirectActive : (adbWasAuthorized && connectionTransport != "DISCONNECTED")
    }

    var canReplaceApplicationNow: Bool {
        canInstallAppUpdate && ReceptionMaintenancePolicy.permitsReplacement(
            monitoring: liveSyncEnabled, state: livePhoneState,
            connected: phoneConnectedForAppUpdate,
            snapshotAge: lastAdvancingPhoneObservation.map { Date().timeIntervalSince($0) })
    }

    private func canReplacePreparedApplication(preparedAt: Date, automatic: Bool) -> Bool {
        canInstallAppUpdate && ReceptionMaintenancePolicy.permitsPreparedReplacement(
            monitoring: liveSyncEnabled, state: livePhoneState,
            connected: phoneConnectedForAppUpdate,
            snapshotAge: lastAdvancingPhoneObservation.map { Date().timeIntervalSince($0) },
            observation: lastAdvancingPhoneObservation, preparedAt: preparedAt,
            userInitiated: !automatic)
    }

    func setAutomaticUpdateMode(_ mode: AutomaticUpdatePolicy) {
        guard !appUpdating, automaticUpdateMode != mode else { return }
        automaticUpdateMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: AutomaticUpdatePolicy.preferenceKey)
        nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.startupDelay
    }

    func checkAutomaticUpdateIfNeeded() {
        // The five-second maintenance tick should do no connection or busy
        // checks for an update that is disabled or not due.
        guard automaticUpdateMode != .off,
              ProcessInfo.processInfo.systemUptime >= nextAutomaticUpdateCheck,
              !appUpdating, canInstallAppUpdate else { return }
        if automaticUpdateMode == .install {
            guard liveSyncEnabled, livePhoneState == "IDLE",
                  phoneConnectedForAppUpdate, canReplaceApplicationNow else { return }
        }
        updateApplication(checkOnly: automaticUpdateMode == .check, automatic: true)
    }

    func updateApplication(checkOnly: Bool = false, automatic: Bool = false) {
        guard !appUpdating, canInstallAppUpdate else { return }
        if automatic {
            guard automaticUpdateMode != .off,
                  checkOnly || (automaticUpdateMode == .install && liveSyncEnabled &&
                                livePhoneState == "IDLE" && canReplaceApplicationNow) else { return }
        }
        nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.retryInterval
        appUpdating = true
        appUpdateVersion = ""
        availableAppUpdate = false
        appUpdateStatus = "正在检查发行版本…"
        appUpdateDownloadedBytes = 0
        appUpdateTotalBytes = nil
        let source = downloadSource
        let channel = updateChannel
        appUpdateTask = Task { [weak self] in
            defer {
                self?.appUpdating = false
                self?.appUpdateTask = nil
            }
            do {
                if checkOnly {
                    let available = try await IncrementalAppUpdater.checkAvailable(channel: channel)
                    try Task.checkCancellation()
                    guard let self, self.updateChannel == channel else { return }
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.successInterval
                    self.availableAppUpdate = available != nil
                    self.appUpdateVersion = available ?? ""
                    self.appUpdateStatus = available != nil ? "发现新版本" :
                        (automatic ? "" : "已是当前发布版本")
                    return
                }
                let prepared = try await IncrementalAppUpdater.prepare(source: source, channel: channel) { [weak self] progress in
                    await MainActor.run { [weak self] in
                        guard let self, self.appUpdateTask?.isCancelled == false else { return }
                        self.appUpdateVersion = progress.version
                        self.appUpdateStatus = progress.stage
                        self.appUpdateTotalBytes = progress.totalBytes
                        self.appUpdateDownloadedBytes = progress.downloadedBytes
                    }
                }
                guard let self else {
                    prepared?.discard()
                    return
                }
                guard let prepared else {
                    try Task.checkCancellation()
                    self.appUpdateVersion = "v\(self.version) (Build \(self.buildNumber))"
                    self.appUpdateStatus = automatic ? "" : "已是当前发布版本"
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.successInterval
                    return
                }
                var scheduled = false
                defer { if !scheduled { prepared.discard() } }
                try Task.checkCancellation()
                let after = Date()
                self.appUpdateStatus = "校验完成，正在确认安装条件…"
                if self.liveSyncEnabled && !self.canReplacePreparedApplication(preparedAt: after, automatic: automatic) {
                    // Connected phones must return a new idle heartbeat.
                    // Explicit offline Mac updates skip the reconnection wait.
                    let deadline = ProcessInfo.processInfo.systemUptime + 30
                    var lastDisplayedStatus = ""
                    if !self.phoneConnectedForAppUpdate {
                        self.resetBridgeRetry()
                        self.nextWiFiDiscoveryAttempt = 0
                    }
                    while ProcessInfo.processInfo.systemUptime < deadline {
                        try Task.checkCancellation()
                        if self.livePhoneState == "RINGING" || self.livePhoneState == "OFFHOOK" {
                            self.appUpdateStatus = "来电或通话优先，未安装更新"
                            return
                        }
                        if self.canReplacePreparedApplication(preparedAt: after, automatic: automatic) { break }
                        if self.useShizukuWiFi { self.autoDiscoverWiFiCompanionIfNeeded() }
                        else { self.autoInspectADBIfNeeded() }
                        self.pollLiveBridge()
                        let status = self.phoneConnectedForAppUpdate
                            ? "校验完成，等待新的空闲状态…"
                            : "校验完成，正在重新连接手机…"
                        if status != lastDisplayedStatus {
                            self.appUpdateStatus = status
                            lastDisplayedStatus = status
                        }
                        try await Task.sleep(nanoseconds: 250_000_000)
                    }
                    try Task.checkCancellation()
                    guard self.canReplacePreparedApplication(preparedAt: after, automatic: automatic) else {
                        let reason: String
                        if !self.phoneConnectedForAppUpdate {
                            reason = "PHONE_DISCONNECTED"
                            self.appUpdateStatus = "手机连接未恢复，未安装 Mac 更新；请检查手机监听及连接后重试"
                        } else if !self.canInstallAppUpdate {
                            reason = "RECEPTION_BUSY"
                            self.appUpdateStatus = "当前接待或维护任务尚未结束，未安装 Mac 更新"
                        } else {
                            reason = "FRESH_IDLE_UNCONFIRMED"
                            self.appUpdateStatus = "手机未返回新的空闲状态，未安装 Mac 更新；请检查监听服务后重试"
                        }
                        self.log(.warn, .system, "Mac 更新空闲检查未通过",
                                 details: ["diagnosis": reason,
                                           "transport": self.useShizukuWiFi ? "WIFI" : "ADB"])
                        return
                    }
                }
                try Task.checkCancellation()
                guard self.canReplacePreparedApplication(preparedAt: after, automatic: automatic),
                      !automatic || (self.automaticUpdateMode == .install && self.liveSyncEnabled &&
                                     self.livePhoneState == "IDLE" && self.phoneConnectedForAppUpdate) else {
                    self.appUpdateStatus = "当前接待或连接状态不允许重启，未安装更新"
                    return
                }
                if !automatic && self.liveSyncEnabled && !self.phoneConnectedForAppUpdate {
                    self.log(.info, .system, "用户主动安装 Mac 更新，手机当前未连接",
                        details: ["stage": "MANUAL_OFFLINE_MAC_UPDATE"])
                }
                let helper = try prepared.scheduleReplacement()
                scheduled = true
                self.appUpdateStatus = "已校验更新，正在重新启动"
                self.log(.info, .system, "已校验增量更新，正在重新启动",
                    details: ["downloadedFiles": String(prepared.downloadedFiles),
                              "downloadedBytes": String(prepared.downloadedBytes)])
                withExtendedLifetime(helper) {
                    self.shutdownForAppExit()
                    NSApp.terminate(nil)
                }
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.cancellationInterval
                    if automatic { self.appUpdateStatus = "" }
                    else if !self.appUpdateStatus.contains("取消") { self.appUpdateStatus = "已取消更新准备" }
                } else if case AppUpdateFailure.installedNewer = error as? AppUpdateFailure ?? .network {
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.successInterval
                    self.appUpdateStatus = automatic ? "" : AppUpdateFailure.installedNewer.message
                } else if automatic && checkOnly {
                    self.appUpdateStatus = ""
                } else {
                    self.appUpdateStatus = "更新未安装：" + ((error as? AppUpdateFailure)?.message ?? "下载或校验失败，请稍后重试")
                }
            }
        }
    }

    func maintainUpdateBackupsIfNeeded() {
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
}
#endif
