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
        !isAudioTestRunning && !blackHoleInstallerBusy &&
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
        let freshIdle = automaticUpdateMode == .install && liveSyncEnabled &&
            livePhoneState == "IDLE" && phoneConnectedForAppUpdate && canReplaceApplicationNow
        switch automaticUpdateMode.action(due: true, busy: false, freshIdle: freshIdle) {
        case .none: return
        case .check: updateApplication(checkOnly: true, automatic: true)
        case .install: updateApplication(automatic: true)
        }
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
        // Retain a known available release across cancellation, network
        // failures and deferred replacement. A successful check may clear it.
        if !availableAppUpdate { appUpdateVersion = "" }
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
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime +
                        self.automaticUpdateMode.nextCheckInterval(updateAvailable: available != nil)
                    self.availableAppUpdate = available != nil
                    self.appUpdateVersion = available ?? ""
                    self.appUpdateStatus = available != nil ? "发现新版本" :
                        (automatic ? "" : "已是当前发布版本")
                    return
                }
                let prepared = try await IncrementalAppUpdater.prepare(source: source, channel: channel) { [weak self] progress in
                    await MainActor.run { [weak self] in
                        guard let self, self.appUpdateTask?.isCancelled == false else { return }
                        // The updater emits a nonempty version only after
                        // validating a newer manifest. Preserve it on failures
                        // during file download or bundle verification.
                        if !progress.version.isEmpty {
                            self.appUpdateVersion = progress.version
                            self.availableAppUpdate = true
                        }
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
                    self.availableAppUpdate = false
                    self.appUpdateVersion = "v\(self.version) (Build \(self.buildNumber))"
                    self.appUpdateStatus = automatic ? "" : "已是当前发布版本"
                    self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime + AutomaticUpdatePolicy.successInterval
                    return
                }
                // Preparation confirmed a newer release. Keep the install
                // entry visible even if final safety checks defer replacement.
                self.availableAppUpdate = true
                var scheduled = false
                defer {
                    if !scheduled {
                        prepared.discard()
                        if automatic {
                            self.nextAutomaticUpdateCheck = ProcessInfo.processInfo.systemUptime +
                                AutomaticUpdatePolicy.cancellationInterval
                        }
                    }
                }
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
                        if !self.canInstallAppUpdate {
                            reason = "RECEPTION_BUSY"
                            self.appUpdateStatus = "当前接待或维护任务尚未结束，未安装 Mac 更新"
                        } else if !self.phoneConnectedForAppUpdate {
                            reason = "PHONE_DISCONNECTED"
                            self.appUpdateStatus = "手机未连接，已暂缓自动安装；可手动安装更新"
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
                    self.availableAppUpdate = false
                    self.appUpdateVersion = ""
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
        guard !appUpdating, canInstallAppUpdate, livePhoneState == "IDLE",
              ProcessInfo.processInfo.systemUptime >= nextUpdateBackupMaintenance else { return }
        nextUpdateBackupMaintenance = ProcessInfo.processInfo.systemUptime + 86400
        updateBackupMaintenanceBusy = true
        Task { [weak self] in
            let moved = await Task.detached(priority: .utility) {
                UpdateBlobCache.pruneExisting()
                return UpdateBackupMaintenance.moveExpiredToTrash()
            }.value
            guard let self else { return }
            self.updateBackupMaintenanceBusy = false
            if moved > 0 { self.log(.info, .system, "旧更新备份已移入废纸篓", details: ["count": String(moved)]) }
        }
    }
}
#endif
