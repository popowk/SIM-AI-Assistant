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
        !adbInstalling && !answerCallBusy && !liveVoiceActive && !liveVoiceStarting &&
        !localModelDownloading && !phoneDiagnosticsCollecting && !webhookSyncBusy &&
        pendingCaptureFinalizations == 0 && !recordingRecoveryBusy &&
        !webhookDrainBusy && !updateBackupMaintenanceBusy && !recordingMaintenanceBusy &&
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
