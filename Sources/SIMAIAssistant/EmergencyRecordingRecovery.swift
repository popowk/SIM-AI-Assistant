#if os(macOS)
import Foundation
import SIMAICore

/// Explicit user-authorized recovery of local checkpoints from prior app
/// launches. Never mixes unsynchronized channels, transcribes or forwards.
enum EmergencyRecordingRecovery {
    struct Candidate: Identifiable {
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
            let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys))
            guard children.count <= 1221 else { return false }
            var channels: [String: [(Int, URL)]] = ["caller": [], "assistant": []]
            for file in children {
                let values = try file.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink == false,
                      let date = values.contentModificationDate, date < before,
                      let size = values.fileSize else { return false }
                let name = file.lastPathComponent
                if name == "README.txt" { guard size <= 4096 else { return false }; continue }
                guard (684...32044).contains(size), name.hasSuffix(".wav") else { return false }
                let stem = String(name.dropLast(4))
                let parts = stem.split(separator: "-", omittingEmptySubsequences: false)
                guard parts.count == 2, ["caller", "assistant"].contains(String(parts[0])),
                      parts[1].count == 4, let n = Int(parts[1]), (1...610).contains(n),
                      name == String(format: "%@-%04d.wav", String(parts[0]), n) else { return false }
                channels[String(parts[0]), default: []].append((n, file))
            }
            var pcm: [String: Data] = [:]
            for name in ["caller", "assistant"] {
                let chunks = (channels[name] ?? []).sorted { $0.0 < $1.0 }
                var data = Data()
                // Checkpoints are written in order. Reject holes rather than
                // silently joining unknown gaps or inventing missing audio.
                for (index, chunk) in chunks.enumerated() {
                    guard chunk.0 == index + 1,
                          let decoded = EmergencyPCMChunk.decode(try Data(contentsOf: chunk.1)),
                          index == chunks.count - 1 || decoded.count == 32000 else { return false }
                    data.append(decoded)
                }
                if !data.isEmpty { pcm[name] = data }
            }
            guard !pcm.isEmpty else { return false }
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
