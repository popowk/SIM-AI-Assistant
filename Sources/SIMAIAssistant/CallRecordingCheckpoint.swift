#if os(macOS)
import Foundation

/// Owner-only local emergency spool, created only from authorized recording
/// frames. It is never scanned or forwarded automatically. Normal completion
/// or consent revocation removes it. Each chunk is independently playable.
final class CallRecordingCheckpoint {
    private let queue = DispatchQueue(label: "simai.recording.checkpoint", qos: .utility)
    private let root: URL
    private let directory: URL
    private var counts = [0, 0]
    private var failed = false
    private var discarded = false
    private var prepared = false
    private var ownsDirectory = false

    init(root: URL, identifier: String) {
        self.root = root
        directory = root.appendingPathComponent("未完成-" + identifier, isDirectory: true)
    }

    func enqueue(_ pcm: Data, uplink: Bool) {
        guard !pcm.isEmpty, pcm.count % 640 == 0 else { return }
        queue.async { [self] in
            guard !discarded, !failed else { return }
            do {
                let fm = FileManager.default
                if !prepared {
                    try fm.createDirectory(at: root, withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700])
                    let rootInfo = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink == false,
                          !fm.fileExists(atPath: directory.path) else {
                        failed = true
                        return
                    }
                    try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                        attributes: [.posixPermissions: 0o700])
                    ownsDirectory = true
                    let note = "未完成的本地应急录音；可能不完整。仅在具备必要授权时查看或保留，无法确认授权时请删除。不自动转发。\n"
                    try write(Data(note.utf8), name: "README.txt")
                    prepared = true
                }
                let index = uplink ? 1 : 0
                counts[index] += 1
                let name = String(format: "%@-%04d.wav", uplink ? "assistant" : "caller", counts[index])
                try write(LocalCallCapture.wav(pcm), name: name)
            } catch { failed = true }
        }
    }

    func flush() -> Bool {
        queue.sync { prepared && !failed && !discarded }
    }

    func discard() {
        queue.sync {
            discarded = true
            if ownsDirectory { try? FileManager.default.removeItem(at: directory) }
        }
    }

    private func write(_ data: Data, name: String) throws {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
#endif
