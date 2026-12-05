import Foundation

/// Validate a user's selected archive before any file mutation. No arbitrary
/// paths, symbolic links, unrelated child files or active checkpoints.
public enum CallRecordDeletionPolicy {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey
    ]

    private static func directory(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: keys) else { return false }
        return v.isDirectory == true && v.isSymbolicLink == false
    }

    public static func targets(root: URL, id: String, checkpointBefore: Date) -> [URL]? {
        let fm = FileManager.default
        guard UUID(uuidString: id) != nil, directory(root) else { return nil }
        let archive = root.appendingPathComponent(id, isDirectory: true)
        guard directory(archive),
              let children = try? fm.contentsOfDirectory(at: archive, includingPropertiesForKeys: Array(keys)) else { return nil }
        let names = Set(children.map(\.lastPathComponent))
        let allowed: Set<String> = ["caller.wav", "assistant.wav", "mixed.wav", "transcript.txt", "recording-info.json", ".DS_Store"]
        guard names.isSubset(of: allowed), names.contains("transcript.txt"),
              children.allSatisfy({ url in
                  guard let v = try? url.resourceValues(forKeys: keys) else { return false }
                  return v.isRegularFile == true && v.isSymbolicLink == false
              }) else { return nil }
        if !names.contains("mixed.wav") {
            // Emergency restores deliberately lack a mixed track.
            let metadata = archive.appendingPathComponent("recording-info.json")
            guard names.contains("caller.wav") || names.contains("assistant.wav"),
                  names.contains("recording-info.json"),
                  let size = try? metadata.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...65_536).contains(size),
                  let data = try? Data(contentsOf: metadata),
                  let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  info["recoveredEmergency"] as? Bool == true else { return nil }
        }

        let checkpoint = root.appendingPathComponent("未完成-" + id, isDirectory: true)
        guard fm.fileExists(atPath: checkpoint.path) else { return [archive] }
        guard directory(checkpoint),
              let modified = (try? checkpoint.resourceValues(forKeys: keys))?.contentModificationDate,
              modified < checkpointBefore,
              let pieces = try? fm.contentsOfDirectory(at: checkpoint, includingPropertiesForKeys: Array(keys)),
              pieces.count <= 1222 else { return nil }
        for piece in pieces {
            let name = piece.lastPathComponent
            guard let v = try? piece.resourceValues(forKeys: keys),
                  v.isRegularFile == true, v.isSymbolicLink == false,
                  let modified = v.contentModificationDate, modified < checkpointBefore else { return nil }
            if name == "README.txt" || name == ".DS_Store" { continue }
            guard name.range(of: #"^(caller|assistant)-[0-9]{4}\.wav$"#, options: .regularExpression) != nil,
                  let n = Int(name.dropLast(4).suffix(4)), (1...610).contains(n) else { return nil }
        }
        return [checkpoint, archive]
    }
}
