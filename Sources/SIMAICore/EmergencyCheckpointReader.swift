import Foundation

/// Validate the exact, bounded on-disk checkpoint format. Never join a
/// missing chunk or infer alignment between the independent audio channels.
public enum EmergencyCheckpointReader {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        .contentModificationDateKey, .fileSizeKey
    ]

    public static func read(_ source: URL, before: Date) throws -> [String: Data]? {
        let root = try source.resourceValues(forKeys: keys)
        guard root.isDirectory == true, root.isSymbolicLink == false,
              let modified = root.contentModificationDate, modified < before else { return nil }
        let children = try FileManager.default.contentsOfDirectory(at: source,
            includingPropertiesForKeys: Array(keys))
        // Two channels of at most 610 chunks, plus README and Finder metadata.
        guard children.count <= 1222 else { return nil }
        var channels: [String: [(Int, URL)]] = ["caller": [], "assistant": []]
        for file in children {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink == false,
                  let date = values.contentModificationDate, date < before,
                  let size = values.fileSize else { return nil }
            let name = file.lastPathComponent
            if name == "README.txt" {
                guard (0...4096).contains(size) else { return nil }
                continue
            }
            if name == ".DS_Store" {
                guard (0...1_048_576).contains(size) else { return nil }
                continue
            }
            guard (684...32044).contains(size), name.hasSuffix(".wav") else { return nil }
            let parts = name.dropLast(4).split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, ["caller", "assistant"].contains(String(parts[0])),
                  parts[1].count == 4, let n = Int(parts[1]), (1...610).contains(n),
                  name == String(format: "%@-%04d.wav", String(parts[0]), n) else { return nil }
            channels[String(parts[0]), default: []].append((n, file))
        }
        var pcm: [String: Data] = [:]
        for name in ["caller", "assistant"] {
            let chunks = (channels[name] ?? []).sorted { $0.0 < $1.0 }
            var data = Data()
            for (index, chunk) in chunks.enumerated() {
                guard chunk.0 == index + 1,
                      let decoded = EmergencyPCMChunk.decode(try Data(contentsOf: chunk.1)),
                      index == chunks.count - 1 || decoded.count == 32000 else { return nil }
                data.append(decoded)
            }
            if !data.isEmpty { pcm[name] = data }
        }
        return pcm.isEmpty ? nil : pcm
    }
}
