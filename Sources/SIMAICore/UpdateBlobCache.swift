#if canImport(CryptoKit)
import Foundation
import CryptoKit

/// Best-effort content-addressed cache for official incremental releases.
/// A cached blob never replaces the authority of the current manifest.
public enum UpdateBlobCache {
    private static func validHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func digest(_ file: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sameFile(_ url: URL, size: Int, hash: String) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              v.isRegularFile == true, v.isSymbolicLink == false, v.fileSize == size else { return false }
        return (try? digest(url)) == hash
    }

    // Cache is optional and never authoritative. Only the current official
    // manifest can authorize reuse; the staged and final copies are verified.
    public static func directory(createIfNeeded: Bool = true) -> URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let root = base.appendingPathComponent("com.simai.assistant-update-blobs-v1", isDirectory: true)
        do {
            if createIfNeeded {
                try fm.createDirectory(at: root, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
            }
            guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
                  let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  let attrs = try? fm.attributesOfItem(atPath: root.path),
                  let permissions = attrs[.posixPermissions] as? NSNumber,
                  permissions.intValue & 0o077 == 0 else { return nil }
            return root
        } catch { return nil }
    }

    /// Reuse the idle maintenance worker without creating an unused cache.
    public static func pruneExisting() {
        if let root = directory(createIfNeeded: false) { prune(root) }
    }

    public static func prune(_ root: URL, now: Date = Date(), maxBytes: Int64 = 512 * 1024 * 1024) {
        let fm = FileManager.default
        guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
              let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys:
                [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]) else { return }
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        var retained: [(URL, Int64, Date)] = []
        var total: Int64 = 0
        for file in files {
            let name = file.lastPathComponent
            guard name.range(of: #"^[0-9a-f]{64}\.bin$"#, options: .regularExpression) != nil ||
                  name.range(of: #"^partial-[0-9A-Fa-f-]{36}\.tmp$"#, options: .regularExpression) != nil,
                  let values = try? file.resourceValues(forKeys:
                    [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let modified = values.contentModificationDate, let size = values.fileSize else { continue }
            if modified < cutoff, (try? fm.removeItem(at: file)) != nil { continue }
            total += Int64(size)
            retained.append((file, Int64(size), modified))
        }
        // Target 512 MiB; leave active temporary files and deletion failures alone.
        for (file, size, _) in retained.sorted(by: { $0.2 < $1.2 }) where total > max(0, maxBytes) {
            // Another instance may be writing a temporary file; leave it alone
            // until it expires. Normal operation publishes only complete blobs.
            guard file.pathExtension == "bin" else { continue }
            if (try? fm.removeItem(at: file)) != nil { total -= size }
        }
    }

    public static func stage(_ blob: IncrementalUpdateManifest.Blob, root: URL, destination: URL) -> Bool {
        let fm = FileManager.default
        let file = root.appendingPathComponent(blob.hash + ".bin")
        guard validHash(blob.hash), root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
              sameFile(file, size: blob.size, hash: blob.hash) else { return false }
        do {
            try Task.checkCancellation()
            try fm.copyItem(at: file, to: destination)
            guard sameFile(destination, size: blob.size, hash: blob.hash) else {
                try? fm.removeItem(at: destination)
                return false
            }
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return true
        } catch {
            try? fm.removeItem(at: destination)
            return false
        }
    }

    public static func store(_ file: URL, blob: IncrementalUpdateManifest.Blob, root: URL) {
        let fm = FileManager.default
        guard !Task.isCancelled, validHash(blob.hash),
              root.resolvingSymlinksInPath().path == root.standardizedFileURL.path else { return }
        let destination = root.appendingPathComponent(blob.hash + ".bin")
        let temporary = root.appendingPathComponent("partial-" + UUID().uuidString + ".tmp")
        defer { try? fm.removeItem(at: temporary) }
        do {
            // Do not overwrite an existing cache entry. An invalid entry
            // can be removed only if it is a regular file, never a symlink.
            if fm.fileExists(atPath: destination.path) {
                if sameFile(destination, size: blob.size, hash: blob.hash) {
                    try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                    return
                }
                guard !Task.isCancelled,
                      let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false else { return }
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: file, to: temporary)
            guard sameFile(temporary, size: blob.size, hash: blob.hash) else { return }
            // Copying preserves the source timestamp. Cache age must instead
            // reflect when verified content was last admitted or reused.
            try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: temporary.path)
            try Task.checkCancellation()
            try fm.moveItem(at: temporary, to: destination)
        } catch { /* Cache failure must not fail the update. */ }
    }

}
#endif
