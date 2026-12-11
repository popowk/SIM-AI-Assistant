#if os(macOS)
import Foundation
import SIMAICore

/// Explicit user-authorized recovery of local checkpoints from prior app
/// launches. Never mixes unsynchronized channels, transcribes or forwards.
enum EmergencyRecordingRecovery {
    struct Candidate: Identifiable, Sendable {
        let id: String
        let date: Date
    }
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey
    ]
    private static func realDirectory(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: keys) else { return false }
        return v.isDirectory == true && v.isSymbolicLink == false
    }
    private static func folder(root: URL, id: String) -> URL {
        root.appendingPathComponent("未完成-" + id, isDirectory: true)
    }
    private static func target(root: URL, id: String) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }
    static func candidates(root: URL, before: Date) -> [Candidate] {
        let fm = FileManager.default
        guard realDirectory(root),
              let urls = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url -> Candidate? in
            let name = url.lastPathComponent
            guard name.hasPrefix("未完成-") else { return nil }
            let id = String(name.dropFirst("未完成-".count))
            guard UUID(uuidString: id) != nil, realDirectory(url),
                  !fm.fileExists(atPath: target(root: root, id: id).path),
                  let date = (try? url.resourceValues(forKeys: keys))?.contentModificationDate,
                  date < before else { return nil }
            return Candidate(id: id, date: date)
        }.sorted { $0.date > $1.date }
    }
    static func restore(_ candidate: Candidate, root: URL, before: Date) -> Bool {
        let fm = FileManager.default
        guard UUID(uuidString: candidate.id) != nil, realDirectory(root),
              candidates(root: root, before: before).contains(where: { $0.id == candidate.id }) else { return false }
        let source = folder(root: root, id: candidate.id)
        let destination = target(root: root, id: candidate.id)
        let stage = root.appendingPathComponent(".restore-" + UUID().uuidString, isDirectory: true)
        do {
            guard let pcm = try EmergencyCheckpointReader.read(source, before: before) else { return false }
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: stage) }
            func write(_ data: Data, _ name: String) throws {
                let url = stage.appendingPathComponent(name)
                try data.write(to: url, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            for (name, data) in pcm { try write(LocalCallCapture.wav(data), name + ".wav") }
            try write(Data("异常退出后的本地应急录音恢复。可能缺失；双路不同步；未自动转写或转发。".utf8), "transcript.txt")
            let metadata: [String: Any] = [
                "schema": 3, "recoveredEmergency": true,
                "callerDurationMs": (pcm["caller"]?.count ?? 0) / 32,
                "assistantDurationMs": (pcm["assistant"]?.count ?? 0) / 32
            ]
            try write(try JSONSerialization.data(withJSONObject: metadata), "recording-info.json")
            // Same-volume directory rename; leave original source intact.
            try fm.moveItem(at: stage, to: destination)
            return true
        } catch { return false }
    }
}
#endif
