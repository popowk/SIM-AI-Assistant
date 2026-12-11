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
    // Reuse the idle maintenance tick; never clear all logs or contact the phone automatically.
    func maintainLogsIfNeeded(now: Date = Date()) {
        let uptime = ProcessInfo.processInfo.systemUptime
        guard autoLogCleanupEnabled, uptime >= nextLogCleanupAt,
              !callInProgress, !answerCallBusy, !phoneDiagnosticsCollecting,
              !adbInstalling, !appUpdating else { return }
        nextLogCleanupAt = uptime + 3600
        do {
            let deleted = try logs.cleanup(olderThanDays: 7, referenceDate: now)
            if deleted.fileCount > 0 {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(secondsFromGMT: 0)!
                let cutoff = calendar.startOfDay(for: now.addingTimeInterval(-7 * 86_400))
                events.removeAll { $0.timestamp < cutoff }
                lastError = events.first(where: { $0.level == .error })
                logger.info("自动清理 7 天前的应用日志：\(deleted.fileCount) 个文件")
            }
        } catch {
            logger.error("自动清理旧日志失败：\((error as NSError).code)")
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
                let wifiSelected = useShizukuWiFi
                let wireless = wifiSelected ? shizukuTransport : nil
                Task { [weak self] in
                    let result = await PhoneDiagnosticsCollector.clear(
                        wifiSelected: wifiSelected, wireless: wireless,
                        adbPath: path, expectedSerial: serial)
                    guard let self else { return }
                    self.phoneDiagnosticsCollecting = false
                    self.phoneDiagnosticsStatus = PhoneDiagnosticClearReply.message(result)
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
    }
}
#endif
