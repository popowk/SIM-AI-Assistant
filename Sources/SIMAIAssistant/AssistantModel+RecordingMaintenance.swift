#if os(macOS)
import AppKit
import Foundation
import SIMAICore

/// Recording retention, recovery and local-library actions.
/// File movement runs off the main actor; state changes remain serialized on AssistantModel.
@MainActor
extension AssistantModel {
    func recoverEmergencyRecording(_ candidate: EmergencyRecordingRecovery.Candidate) {
        guard !recordingRecoveryBusy, !recordingMaintenanceBusy, !appUpdating, !adbInstalling, pendingCaptureFinalizations == 0,
              !liveVoiceActive, !liveVoiceStarting, livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        recordingRecoveryBusy = true
        let cutoff = recordingRecoveryCutoff
        Task { [weak self] in
            let succeeded = await Task.detached(priority: .utility) {
                EmergencyRecordingRecovery.restore(candidate, root: LocalCallCapture.directory, before: cutoff)
            }.value
            guard let self else { return }
            self.recordingRecoveryBusy = false
            self.alertText = succeeded ? "已恢复本机应急录音，原始片段仍保留，未转发" : "未能恢复应急录音，原始文件未删除"
            self.log(succeeded ? .info : .warn, .audio, "应急录音人工恢复结果",
                details: ["stage": succeeded ? "CHECKPOINT_RECOVERED_LOCAL_ONLY" : "CHECKPOINT_RECOVERY_FAILED"])
        }
    }

    var canDeleteCallRecording: Bool {
        !callInProgress && !recordingMaintenanceBusy && !recordingRecoveryBusy &&
        !appUpdating && !adbInstalling && pendingCaptureFinalizations == 0
    }

    func deleteCallRecording(id: String) async -> Bool {
        guard canDeleteCallRecording else { return false }
        recordingMaintenanceBusy = true
        let cutoff = recordingRecoveryCutoff
        defer { recordingMaintenanceBusy = false }
        return await Task.detached(priority: .utility) {
            CallRecordingMaintenance.moveRecordToTrash(root: LocalCallCapture.directory,
                                                       id: id, checkpointBefore: cutoff)
        }.value
    }

    func setRecordingRetentionDays(_ days: Int) {
        recordingRetentionDays = RecordingMaintenancePolicy.normalized(days)
        UserDefaults.standard.set(recordingRetentionDays, forKey: "SIMAI_RECORDING_RETENTION_DAYS")
        nextRecordingMaintenance = 0
    }

    func maintainRecordingsIfNeeded() {
        guard recordingRetentionDays > 0, !recordingMaintenanceBusy, !appUpdating,
              !recordingRecoveryBusy, pendingCaptureFinalizations == 0, !phoneDiagnosticsCollecting,
              ProcessInfo.processInfo.systemUptime >= nextRecordingMaintenance, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState == "IDLE" else { return }
        let days = recordingRetentionDays
        nextRecordingMaintenance = ProcessInfo.processInfo.systemUptime + 3600
        recordingMaintenanceBusy = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                CallRecordingMaintenance.moveExpiredToTrash(root: LocalCallCapture.directory, days: days)
            }.value
            guard let self else { return }
            self.recordingMaintenanceBusy = false
            if result.moved > 0 || result.failed > 0 {
                self.log(result.failed > 0 ? .warn : .info, .diagnostic, "到期录音清理完成",
                    details: ["movedToTrash": String(result.moved), "failed": String(result.failed)])
            }
        }
    }

    func openLocalRecordings() {
        let url = LocalCallCapture.directory
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(url)
        } catch { alertText = "无法打开本地录音目录" }
    }
}
#endif
