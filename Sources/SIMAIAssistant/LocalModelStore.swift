#if os(macOS)
import Foundation
import CryptoKit
import SIMAICore

/// Model weights are deliberately not bundled. The pinned revision and build-time
/// checksums are shared with the ASR fixture test. No network access occurs on load.
enum LocalModelStore {
    static let revision = "204ad334e2e683fd295359930cc16fc0432a23ac"
    static let names = ["encoder-epoch-99-avg-1.int8.onnx", "decoder-epoch-99-avg-1.int8.onnx",
                        "joiner-epoch-99-avg-1.int8.onnx", "tokens.txt"]
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SIM-AI-Assistant/Models", isDirectory: true)
            .appendingPathComponent(revision, isDirectory: true)
    }
    enum ModelError: Error { case manifest, checksum, download }
    private static func manifest() throws -> [String: String] {
        guard let root = Bundle.main.resourceURL else { throw ModelError.manifest }
        let url = root.appendingPathComponent("LocalReception/model-sha256.txt")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var result: [String: String] = [:]
        for line in lines {
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            if fields.count == 2 { result[String(fields[1])] = String(fields[0]).lowercased() }
        }
        guard names.allSatisfy({ result[$0]?.count == 64 }) else { throw ModelError.manifest }
        return result
    }
    private static func checksum(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0 else { throw ModelError.checksum }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", Int($0)) }.joined()
    }
    static var filesPresent: Bool {
        names.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }
    static func validate() -> Bool {
        guard let hashes = try? manifest() else { return false }
        return names.allSatisfy { (try? checksum(directory.appendingPathComponent($0))) == hashes[$0] }
    }
    static func download(source: DownloadSource = .official) async throws {
        if validate() { return }
        let hashes = try manifest()
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = parent.appendingPathComponent(".download-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        var downloadOrder = DownloadAttemptOrder(source.modelBases(revision: revision))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for name in names {
            try Task.checkCancellation()
            let destination = stage.appendingPathComponent(name)
            let cached = directory.appendingPathComponent(name)
            if (try? checksum(cached)) == hashes[name] {
                try fm.copyItem(at: cached, to: destination)
                guard try checksum(destination) == hashes[name] else { throw ModelError.checksum }
                continue
            }
            var downloaded = false
            var lastError: Error = ModelError.download
            for base in downloadOrder.endpoints {
                try Task.checkCancellation()
                do {
                    let (tmp, response) = try await session.download(from: base.appendingPathComponent(name))
                    defer { try? fm.removeItem(at: tmp) }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          http.url?.scheme == "https", try checksum(tmp) == hashes[name] else { throw ModelError.checksum }
                    try fm.moveItem(at: tmp, to: destination)
                    downloadOrder.verified(base)
                    downloaded = true
                    break
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
            guard downloaded else { throw lastError }
        }
        try Task.checkCancellation()
        guard names.allSatisfy({ (try? checksum(stage.appendingPathComponent($0))) == hashes[$0] }) else {
            throw ModelError.checksum
        }
        if fm.fileExists(atPath: directory.path) {
            _ = try fm.replaceItemAt(directory, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: directory)
        }
        guard validate() else { throw ModelError.checksum }
    }
}
#endif
