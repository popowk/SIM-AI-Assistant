import Foundation

/// Publish a complete recording in one same-volume directory rename.
/// An incomplete final directory must never hide a recoverable checkpoint.
public enum RecordingArchiveTransaction {
    private static let expected: Set<String> = [
        "caller.wav", "assistant.wav", "mixed.wav", "transcript.txt", "recording-info.json"
    ]

    public static func publish(root: URL, id: String, write: (URL) throws -> Void) throws {
        let fm = FileManager.default
        guard UUID(uuidString: id) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let rootInfo = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let destination = root.appendingPathComponent(id, isDirectory: true)
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let stage = root.appendingPathComponent(".archive-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        try write(stage)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let files = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: Array(keys))
        guard Set(files.map(\.lastPathComponent)) == expected else {
            throw CocoaError(.fileWriteUnknown)
        }
        for file in files {
            let info = try file.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink == false else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        // FileManager.moveItem refuses to overwrite an existing destination.
        try fm.moveItem(at: stage, to: destination)
    }
}
