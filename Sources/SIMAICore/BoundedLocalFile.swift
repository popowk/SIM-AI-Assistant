import Foundation

/// Read small local metadata and transcript files without allocating the
/// entire contents of an unexpectedly large or growing file.
public enum BoundedLocalFile {
    public static func read(_ file: URL, limit: Int) -> Data? {
        guard limit >= 0, limit < Int.max,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size >= 0, size <= limit else { return nil }
        do {
            let stream = try FileHandle(forReadingFrom: file)
            defer { try? stream.close() }
            var bytes = Data()
            while bytes.count <= limit {
                let count = min(64 * 1024, limit + 1 - bytes.count)
                guard count > 0, let chunk = try stream.read(upToCount: count), !chunk.isEmpty else { break }
                bytes.append(chunk)
            }
            guard bytes.count == size, bytes.count <= limit else { return nil }
            return bytes
        } catch { return nil }
    }
}
