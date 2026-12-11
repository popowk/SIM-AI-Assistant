import Foundation

public struct IncrementalUpdateManifest: Decodable {
    public struct Entry: Decodable {
        public let path: String
        public let kind: String
        public let sha256: String?
        public let size: Int?
        public let mode: Int?
        public let target: String?
    }
    public let schema: Int
    public let bundleIdentifier: String
    public let version: String
    public let build: Int
    public let architecture: String
    public let entries: [Entry]

    private static func safeComponent(_ part: String) -> Bool {
        part != "." && part != ".." && part.utf8.count <= 200 &&
        part.range(of: "^[A-Za-z0-9_.+-]+$", options: .regularExpression) != nil
    }

    public var isValid: Bool {
        guard schema == 1, bundleIdentifier == "com.simai.assistant",
              architecture == "arm64", (1...1_000_000).contains(build),
              version.range(of: "^[0-9]{1,6}\\.[0-9]{1,6}\\.[0-9]{1,6}$", options: .regularExpression) != nil,
              (1...256).contains(entries.count) else { return false }
        var paths = Set<String>(), total = 0
        var sizesByHash: [String: Int] = [:]
        var entriesByPath: [String: Entry] = [:]
        for entry in entries {
            let parts = entry.path.components(separatedBy: "/")
            guard parts.count >= 2, parts.count <= 12, parts.first == "Contents",
                  parts.allSatisfy(Self.safeComponent),
                  paths.insert(entry.path.lowercased()).inserted else { return false }
            entriesByPath[entry.path] = entry
            if entry.kind == "file" {
                guard let hash = entry.sha256, hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                      let size = entry.size, (0...268_435_456).contains(size),
                      entry.mode == 420 || entry.mode == 493, entry.target == nil else { return false }
                if let previous = sizesByHash[hash], previous != size { return false }
                sizesByHash[hash] = size
                total += size
                guard total <= 536_870_912 else { return false }
            } else if entry.kind == "symlink" {
                guard let target = entry.target, Self.safeComponent(target),
                      entry.sha256 == nil, entry.size == nil, entry.mode == nil else { return false }
            } else { return false }
        }
        for entry in entries {
            let components = entry.path.components(separatedBy: "/")
            for i in 1..<components.count {
                guard !paths.contains(components.prefix(i).joined(separator: "/").lowercased()) else { return false }
            }
            if entry.kind == "symlink", let target = entry.target {
                let parent = components.dropLast().joined(separator: "/") + "/"
                var next = parent + target
                var visited: Set<String> = [entry.path]
                while true {
                    guard visited.insert(next).inserted,
                          let item = entriesByPath[next] else { return false }
                    if item.kind == "file" { break }
                    guard let link = item.target else { return false }
                    next = parent + link
                }
            }
        }
        return entries.contains { $0.path == "Contents/Info.plist" && $0.kind == "file" } &&
            entries.contains { $0.path == "Contents/MacOS/SIMAIAssistant" && $0.kind == "file" && $0.mode == 493 } &&
            entries.contains { $0.path == "Contents/_CodeSignature/CodeResources" && $0.kind == "file" }
    }

    public struct Blob: Equatable, Sendable {
        public let hash: String
        public let size: Int
    }

    /// Stable manifest order, with one request per distinct missing hash.
    public func missingBlobs(reusableHashes: Set<String>) -> [Blob] {
        guard isValid else { return [] }
        var seen = reusableHashes
        return entries.compactMap { entry in
            guard entry.kind == "file", let hash = entry.sha256, let size = entry.size,
                  seen.insert(hash).inserted else { return nil }
            return Blob(hash: hash, size: size)
        }
    }

    public func requiredDownloadBytes(reusableHashes: Set<String>) -> Int {
        missingBlobs(reusableHashes: reusableHashes).reduce(0) { $0 + $1.size }
    }

}
