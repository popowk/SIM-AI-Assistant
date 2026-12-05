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
        !adbInstalling && !smsSendBusy && !answerCallBusy && !liveVoiceActive && !liveVoiceStarting &&
        !localModelDownloading && !phoneDiagnosticsCollecting && !webhookSyncBusy &&
        !wifiTrustImporting && !shizukuLaunching && !incomingVoicePending && !incomingPreflightRunning &&
        pendingCaptureFinalizations == 0 && !recordingRecoveryBusy &&
        !webhookDrainBusy && !updateBackupMaintenanceBusy && !recordingMaintenanceBusy &&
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

    var canReplaceApplicationNow: Bool {
        canInstallAppUpdate && ReceptionMaintenancePolicy.permitsReplacement(
            monitoring: liveSyncEnabled, state: livePhoneState,
            connected: useShizukuWiFi ? wifiDirectActive : (adbWasAuthorized && connectionTransport != "DISCONNECTED"),
            snapshotAge: lastAdvancingPhoneObservation.map { Date().timeIntervalSince($0) })
    }

    func updateApplication() {
        guard !appUpdating, canInstallAppUpdate else { return }
        appUpdating = true
        appUpdateVersion = ""
        appUpdateStatus = "正在检查发行版本…"
        appUpdateDownloadedBytes = 0
        appUpdateTotalBytes = nil
        appUpdateTask = Task { [weak self] in
            defer {
                self?.appUpdating = false
                self?.appUpdateTask = nil
            }
            do {
                let prepared = try await IncrementalAppUpdater.prepare { [weak self] progress in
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
                    self.appUpdateStatus = "已是当前发布版本"
                    return
                }
                var scheduled = false
                defer { if !scheduled { prepared.discard() } }
                try Task.checkCancellation()
                self.appUpdateStatus = "校验完成，正在确认手机空闲…"
                if self.liveSyncEnabled {
                    // Require an observation taken after the candidate has
                    // been prepared. Do not restart on a cached IDLE snapshot.
                    let after = Date()
                    for _ in 0..<40 {
                        try Task.checkCancellation()
                        guard self.canInstallAppUpdate else { break }
                        self.pollLiveBridge()
                        if let last = self.lastAdvancingPhoneObservation, last >= after,
                           self.canReplaceApplicationNow { break }
                        try await Task.sleep(nanoseconds: 250_000_000)
                    }
                    guard let last = self.lastAdvancingPhoneObservation, last >= after else {
                        self.appUpdateStatus = "无法确认手机空闲，未安装更新"
                        return
                    }
                }
                try Task.checkCancellation()
                guard self.canReplaceApplicationNow else {
                    self.appUpdateStatus = "当前接待或连接状态不允许重启，未安装更新"
                    return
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
                    if !self.appUpdateStatus.contains("取消") { self.appUpdateStatus = "已取消更新准备" }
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
