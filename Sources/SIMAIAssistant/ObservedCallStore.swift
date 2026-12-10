#if os(macOS)
import Foundation
import SIMAICore

/// Separate private metadata store; never included in anonymous diagnostic ZIPs.
enum ObservedCallStore {
    private static var folder: URL {
        LocalCallCapture.directory.deletingLastPathComponent().appendingPathComponent("CallHistory", isDirectory: true)
    }
    private static var file: URL { folder.appendingPathComponent("calls.json") }
    private static func safeFolder() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let v = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard v.isDirectory == true, v.isSymbolicLink == false else { throw CocoaError(.fileWriteNoPermission) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
    static func load() throws -> [ObservedCall] {
        try safeFolder()
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let v = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink == false, let size = v.fileSize, size <= 16 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let records = try JSONDecoder().decode([ObservedCall].self, from: Data(contentsOf: file))
        guard records.count <= 10_000 else { throw CocoaError(.fileReadCorruptFile) }
        return records
    }
    static func save(_ records: [ObservedCall]) throws {
        try safeFolder()
        if FileManager.default.fileExists(atPath: file.path) {
            let v = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink == false else { throw CocoaError(.fileWriteNoPermission) }
        }
        let data = try JSONEncoder().encode(records)
        guard data.count <= 16 * 1024 * 1024, records.count <= 10_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

@MainActor
extension AssistantModel {
    func loadObservedCalls() {
        guard !callHistoryLoaded else { return }
        do {
            observedCalls = try ObservedCallStore.load()
            callHistoryLoaded = true
            callHistoryError = ""
        } catch { callHistoryError = "来电记录读取失败，未覆盖原文件" }
    }
    func setCallHistoryEnabled(_ enabled: Bool) {
        guard !callInProgress else { return }
        if enabled {
            loadObservedCalls()
            guard callHistoryLoaded else { return }
        }
        callHistoryEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_CALL_HISTORY")
        callHistoryTracker.reset()
    }
    func observeCallHistory(_ snapshot: PhoneBridgeSnapshot, events: [PhoneBridgeEvent]) {
        guard callHistoryEnabled else { return }
        loadObservedCalls()
        guard callHistoryLoaded else { return }
        let completed = callHistoryTracker.observe(snapshot, events: events, now: Date())
        guard !completed.isEmpty else { return }
        var next = observedCalls
        let ids = Set(next.map(\.id))
        next.append(contentsOf: completed.filter { !ids.contains($0.id) })
        if next == observedCalls { return }
        // Do not silently delete old calls. Stop at the bounded limit.
        guard next.count <= 10_000 else { callHistoryError = "来电记录已满，请删除旧记录"; return }
        persistObservedCalls(next)
    }
    @discardableResult
    func persistObservedCalls(_ next: [ObservedCall]) -> Bool {
        guard callHistoryLoaded else { return false }
        do {
            try ObservedCallStore.save(next)
            observedCalls = next
            callHistoryError = ""
            return true
        } catch {
            callHistoryError = "来电记录保存失败"
            return false
        }
    }
    func deleteObservedCall(_ id: String) {
        guard !callInProgress, !appUpdating else { return }
        _ = persistObservedCalls(observedCalls.filter { $0.id != id })
    }
    func saveObservedCallNote(_ id: String, note: String) {
        guard !callInProgress, !appUpdating, note.count <= 300,
              let i = observedCalls.firstIndex(where: { $0.id == id }) else { return }
        var next = observedCalls
        next[i].note = note
        _ = persistObservedCalls(next)
    }
}
#endif
