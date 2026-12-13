#if os(macOS)
import Foundation
import SwiftUI
import AVFoundation
import SIMAICore

/// Browses completed local archives only. Never auto-uploads or opens
/// incomplete emergency recordings; those remain in the recording directory.
struct CallRecordingsView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss
    @State private var records: [Record] = []
    @State private var reloadID = UUID()
    @State private var loadingRecords = true
    @State private var historyTab = false
    @State private var selected: String?
    @State private var search = ""
    @State private var transcript = ""
    @State private var showCoverage = false
    @State private var deleteSelection: Record?
    @State private var confirmDelete = false
    @State private var deletionFailed = false
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var channel = "mixed"
    @State private var message = ""
    @State private var proposedRetention = 0
    @State private var confirmRetention = false
    @State private var recoverable: [EmergencyRecordingRecovery.Candidate] = []
    @State private var recoverySelection: EmergencyRecordingRecovery.Candidate?
    @State private var confirmRecovery = false
    private var callActive: Bool {
        model.callInProgress
    }
    private struct Record: Identifiable, Equatable, Sendable {
        let id: String
        let folder: URL
        let date: Date
        let seconds: Double?
        let callerNumber: String?
        let simSlot: Int?
        let coverage: String
        let recovered: Bool
        let channels: [String]
        var label: String { date.formatted(date: .abbreviated, time: .standard) + (simSlot.map { " · SIM \($0 + 1)" } ?? "") + (recovered ? " · 应急恢复" : "") }
    }
    private var filtered: [Record] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return records }
        return records.filter { $0.label.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) || ($0.callerNumber?.localizedCaseInsensitiveContains(query) ?? false) }
    }
    // Detail and destructive actions must refer to a visible search result.
    private var current: Record? { filtered.first { $0.id == selected } }

    var body: some View {
        recoveryDialogs
            .onChange(of: model.recordingRecoveryBusy) { busy in if !busy { reload() } }
            .onChange(of: model.recordingMaintenanceBusy) { busy in
                if busy { stop() } else { reload() }
            }
            .onChange(of: model.pendingCaptureFinalizations) { pending in if pending == 0 { reload() } }
            .task(id: reloadID) { await refreshRecords() }
            .onDisappear { stop() }
            .onChange(of: selected) { _ in
                showCoverage = false
                stop()
                selectAvailableChannel()
                loadTranscript()
            }
            .onChange(of: search) { _ in
                if !filtered.contains(where: { $0.id == selected }) {
                    // The selection observer owns playback and transcript changes.
                    selected = filtered.first?.id
                }
            }
            .onChange(of: historyTab) { _ in stop() }
            .onChange(of: channel) { _ in stop() }
            .onChange(of: callActive) { active in if active { stop() } }
            // Poll only during playback; the recordings window stays idle without
            // a permanently connected half-second timer.
            .task(id: playing) {
                guard playing else { return }
                while !Task.isCancelled {
                    guard player?.isPlaying == true else { stop(); return }
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    catch { return }
                }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Picker("记录", selection: $historyTab) {
                Text("录音").tag(false)
                Text("来电").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if historyTab {
                ObservedCallsView()
            } else {
                if !recoverable.isEmpty { recoveryPanel }
                TextField("搜索号码、时间或编号", text: $search)
                recordList
                detailPanel
                retentionPicker
            }
        }
        .padding(8)
        .frame(width: 390, height: 560)
    }

    private var header: some View {
        HStack {
            Text("通话记录").font(.headline)
            Spacer()
            if loadingRecords { ProgressView().controlSize(.small).accessibilityLabel("正在读取录音") }
            Menu {
                Button("打开目录") { model.openLocalRecordings() }
                Button("刷新记录") { reload() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.fixedSize().accessibilityLabel("记录操作")
            Button("关闭") { dismiss() }
        }
    }

    private var recoveryPanel: some View {
        DisclosureGroup("恢复应急录音（\(recoverable.count)）") {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recoverable) { candidate in
                        Button("恢复 " + candidate.date.formatted(date: .abbreviated, time: .standard)) {
                            recoverySelection = candidate
                            confirmRecovery = true
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 100)
            .disabled(callActive || model.recordingRecoveryBusy ||
                      model.pendingCaptureFinalizations > 0 || model.appUpdating ||
                      model.adbInstalling || model.recordingMaintenanceBusy)
        }
    }

    private var recordList: some View {
        List(selection: $selected) {
            ForEach(filtered) { record in
                recordRow(record)
                    .tag(record.id)
                    .contextMenu {
                        Button("删除记录", role: .destructive) { requestDelete(record) }
                            .disabled(!model.canDeleteCallRecording)
                    }
            }
        }.frame(height: 140)
    }

    private func recordRow(_ record: Record) -> some View {
        let duration = record.seconds.map { String(format: "%.0f 秒", $0) } ?? "未知时长"
        return VStack(alignment: .leading, spacing: 4) {
            Text(record.callerNumber ?? "未知号码").font(.body.weight(.medium))
            Text(record.label + " · " + duration)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let record = current {
                recordDetails(record)
            } else {
                Text(loadingRecords && records.isEmpty ? "正在读取记录…" :
                     (filtered.isEmpty ? (records.isEmpty ? "暂无通话记录" : "没有匹配记录") : "请选择通话记录"))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func recordDetails(_ record: Record) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.callerNumber ?? "未知号码").font(.headline).textSelection(.enabled)
            Text(record.label).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("录音详情", isExpanded: $showCoverage) {
                Text(record.coverage).font(.caption).foregroundStyle(.secondary)
            }
            Picker("播放", selection: $channel) {
                if record.channels.contains("mixed") { Text("双方").tag("mixed") }
                if record.channels.contains("caller") { Text("来电者").tag("caller") }
                if record.channels.contains("assistant") { Text("助理").tag("assistant") }
            }.pickerStyle(.segmented)
            playbackControls(record)
            ScrollView {
                Text(transcript.isEmpty ? "暂无识别文字" : transcript)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func playbackControls(_ record: Record) -> some View {
        HStack {
            Button(playing ? "停止" : "播放") {
                if playing { stop() } else { play(record) }
            }.disabled(callActive || !record.channels.contains(channel) || model.recordingMaintenanceBusy)
            if !message.isEmpty && !playing {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { requestDelete(record) } label: {
                Image(systemName: "trash")
            }.disabled(!model.canDeleteCallRecording)
                .help("删除记录及对应文件")
                .accessibilityLabel("删除通话记录")
        }
    }

    private var retentionPicker: some View {
        let retention = Binding<Int>(
            get: { model.recordingRetentionDays },
            set: { days in
                if days == 0 { model.setRecordingRetentionDays(0) }
                else { proposedRetention = days; confirmRetention = true }
            }
        )
        return HStack {
            Picker("录音保留", selection: retention) {
                Text("永久保留").tag(0)
                ForEach([7, 30, 90, 180], id: \.self) { days in Text("\(days) 天").tag(days) }
            }.frame(maxWidth: 210).disabled(callActive)
                .help("到期完整录音移入废纸篓；应急录音不自动清理。")
        }
    }

    private func requestDelete(_ record: Record) {
        guard model.canDeleteCallRecording else { return }
        deleteSelection = record
        confirmDelete = true
    }

    private func performDelete() {
        guard let record = deleteSelection else { return }
        deleteSelection = nil
        stop()
        let id = record.id
        Task {
            let deleted = await model.deleteCallRecording(id: id)
            reload()
            deletionFailed = !deleted
        }
    }

    private var deletePrompt: String {
        let number = deleteSelection?.callerNumber ?? "未知号码"
        let date = deleteSelection?.label ?? ""
        return number + " · " + date + "\n录音、文字及对应应急备份将移入废纸篓。"
    }

    private var deleteDialogs: some View {
        content
            .confirmationDialog("删除通话记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除记录及文件", role: .destructive) { performDelete() }
                Button("取消", role: .cancel) { deleteSelection = nil }
            } message: {
                Text(deletePrompt)
            }
            .alert("未能完整删除记录", isPresented: $deletionFailed) {
                Button("确定", role: .cancel) {}
            } message: {
                Text("记录正在使用、文件不符合安全检查或移动失败。请刷新列表后重试。")
            }
    }

    private var recoveryDialogs: some View {
        deleteDialogs
            .confirmationDialog("启用录音自动清理？", isPresented: $confirmRetention, titleVisibility: .visible) {
                Button("确认保留 \(proposedRetention) 天") { model.setRecordingRetentionDays(proposedRetention) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("已完成且超过保留期限的本地录音及文字将自动移入废纸篓。旧录音可能立即符合条件；不会清理应急录音或飞书消息。")
            }
            .confirmationDialog("恢复这份未完成录音？", isPresented: $confirmRecovery, titleVisibility: .visible) {
                Button("确认具备必要授权并恢复") {
                    if let candidate = recoverySelection { model.recoverEmergencyRecording(candidate) }
                    recoverySelection = nil
                }
                Button("取消", role: .cancel) { recoverySelection = nil }
            } message: {
                Text("仅恢复本机已有音频片段。录音可能缺失或不同步，不生成混合录音、不自动转写或转发，保留原始应急文件。无法确认授权时请不要恢复。")
            }
    }

    private func reload() {
        reloadID = UUID()
    }

    @MainActor
    private func refreshRecords() async {
        let request = reloadID
        let root = LocalCallCapture.directory
        let cutoff = model.recordingRecoveryCutoff
        loadingRecords = true
        let worker = Task.detached(priority: .utility) {
            Self.scanRecords(root: root, cutoff: cutoff)
        }
        let snapshot = await withTaskCancellationHandler(operation: {
            await worker.value
        }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, request == reloadID else { return }
        let previous = current
        records = snapshot.records
        recoverable = snapshot.recoverable
        loadingRecords = false
        if !filtered.contains(where: { $0.id == selected }) {
            selected = filtered.first?.id
        } else if previous != current {
            stop()
            selectAvailableChannel()
            loadTranscript()
        }
        // Unchanged selected recording: keep playback, channel and transcript.
    }

    private nonisolated static func scanRecords(root: URL, cutoff: Date)
        -> (records: [Record], recoverable: [EmergencyRecordingRecovery.Candidate]) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]
        guard let rootValues = try? root.resourceValues(forKeys: keys),
              rootValues.isDirectory == true, rootValues.isSymbolicLink == false else { return ([], []) }
        let folders = (try? fm.contentsOfDirectory(at: root,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let recoverable = EmergencyRecordingRecovery.candidates(root: root, before: cutoff)
        let records = folders.compactMap { folder -> Record? in
            guard !Task.isCancelled, UUID(uuidString: folder.lastPathComponent) != nil,
                  let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  safeFile(folder, name: "transcript.txt") != nil,
                  let date = values.creationDate ?? values.contentModificationDate else { return nil }
            var seconds: Double?
            var callerNumber: String?
            var simSlot: Int?
            var recovered = false
            var coverage = "录音完整性未知"
            if let file = safeFile(folder, name: "recording-info.json"),
               let data = boundedRead(file, limit: 64 * 1024),
               let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                recovered = info["recoveredEmergency"] as? Bool == true
                callerNumber = CallRecordNumber.validated(info["callerNumber"] as? String)
                if let slot = info["simSlot"] as? Int, (0..<8).contains(slot) { simSlot = slot }
                if let rx = info["callerDurationMs"] as? Double, let tx = info["assistantDurationMs"] as? Double {
                    seconds = max(rx, tx) / 1000
                }
                if let rx = info["callerFrames"] as? Int, let tx = info["assistantFrames"] as? Int,
                   let received = info["streamReceivedFrames"] as? Int, let sent = info["streamSentFrames"] as? Int {
                    coverage = rx > 0 && tx > 0 && rx == received && tx == sent
                        ? "已保存音频帧与流统计一致（不代表全程无缺失）" : "存在未保存帧或空通道"
                }
                if let gaps = info["callerArrivalGapCount"] as? Int, gaps > 0 {
                    coverage += "；来电音频到达间隔异常 \(gaps) 次"
                }
                if let version = info["downlinkProtocolVersion"] as? Int, version >= 2,
                   let missing = info["downlinkSequenceMissingFrames"] as? Int {
                    if info["endReason"] as? String == "AUDIO_SEQUENCE_INVALID" {
                        coverage += "；协议校验异常，完整性未知"
                    } else {
                        coverage += missing == 0 ? "；各连接段下行序号连续" : "；下行协议缺失 \(missing) 帧"
                    }
                }
                if let recovered = info["transportRecoveryCount"] as? Int, recovered > 0 {
                    coverage += "；音频恢复 \(recovered) 次，中断期间可能缺失"
                }
                if let failed = info["uplinkSocketWriteFailures"] as? Int, failed > 0 {
                    coverage += "；上行写入失败 \(failed) 次"
                }
                if info["downlinkProtocolVersion"] as? Int == 3,
                   let accepted = info["uplinkAckAcceptedFrames"] as? Int,
                   let pending = info["uplinkAckUnconfirmedFrames"] as? Int,
                   let unavailable = info["uplinkAckUnavailableSegments"] as? Int {
                    coverage += "；手机音轨确认 \(accepted) 帧，未确认 \(pending) 帧"
                    if unavailable > 0 { coverage += "；\(unavailable) 段确认不可用" }
                }
                if let lead = info["estimatedConnectToCallerFirstFrameMs"] as? Int {
                    coverage += "；估算接通至来电首帧 \(lead) ms"
                }
                if let tail = info["callerLastFrameToStreamEndMs"] as? Int {
                    coverage += "；来电末帧至本机结束 \(tail) ms（非实际漏录量）"
                }
                if let mixedMs = info["mixedDurationMs"] as? Double {
                    seconds = mixedMs / 1000
                }
            }
            let channels = (recovered ? ["caller", "assistant"] : ["mixed", "caller", "assistant"])
                .filter { safeFile(folder, name: $0 + ".wav") != nil }
            if recovered {
                guard !channels.isEmpty else { return nil }
                coverage = "异常退出后恢复的原始片段；可能缺失，双路时间对齐未知，不自动转发"
            } else {
                guard channels.contains("mixed") else { return nil }
            }
            return Record(id: folder.lastPathComponent, folder: folder, date: date, seconds: seconds, callerNumber: callerNumber, simSlot: simSlot, coverage: coverage, recovered: recovered, channels: channels)
        }.sorted { $0.date > $1.date }
        return (records, recoverable)
    }
    private func selectAvailableChannel() {
        guard let current, !current.channels.contains(channel),
              let first = current.channels.first else { return }
        channel = first
    }

    private nonisolated static func safeFile(_ folder: URL, name: String) -> URL? {
        guard let parent = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              parent.isDirectory == true, parent.isSymbolicLink == false else { return nil }
        let file = folder.appendingPathComponent(name)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
        return file
    }
    private nonisolated static func boundedRead(_ file: URL, limit: Int) -> Data? {
        BoundedLocalFile.read(file, limit: limit)
    }
    private func loadTranscript() {
        transcript = ""
        guard let record = current, let url = Self.safeFile(record.folder, name: "transcript.txt"),
              let data = Self.boundedRead(url, limit: 256 * 1024) else { return }
        transcript = String(decoding: data, as: UTF8.self)
    }
    private func play(_ record: Record) {
        stop()
        guard !callActive, !model.recordingMaintenanceBusy, record.channels.contains(channel),
              let file = Self.safeFile(record.folder, name: channel + ".wav") else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: file)
            player = audio
            playing = audio.play()
            message = playing ? "播放中" : "无法播放"
        } catch { message = "无法播放此录音" }
    }
    private func stop() {
        player?.stop(); player = nil; playing = false; message = ""
    }
}
#endif
