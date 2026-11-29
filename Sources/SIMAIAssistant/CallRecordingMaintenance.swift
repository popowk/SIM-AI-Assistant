#if os(macOS)
import Foundation
import SIMAICore

enum CallRecordingMaintenance {
    /// Move only known, fully completed archives to the user's Trash.
    /// Unknown files, symlinks, incomplete checkpoints and old pre-metadata
    /// archives are deliberately excluded.
    static func moveExpiredToTrash(root: URL, days: Int) -> (moved: Int, failed: Int) {
        guard RecordingMaintenancePolicy.normalized(days) > 0 else { return (0, 0) }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]
        guard let rootValues = try? root.resourceValues(forKeys: keys),
              rootValues.isDirectory == true, rootValues.isSymbolicLink == false,
              let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else { return (0, 0) }
        let expected: Set<String> = ["caller.wav", "assistant.wav", "mixed.wav", "transcript.txt", "recording-info.json"]
        var moved = 0, failed = 0
        let now = Date()
        for folder in folders {
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  let modified = values.contentModificationDate,
                  let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)),
                  Set(children.map(\.lastPathComponent)) == expected else { continue }
            var latest = modified
            var safe = true
            for child in children {
                guard let v = try? child.resourceValues(forKeys: keys),
                      v.isRegularFile == true, v.isSymbolicLink == false,
                      let date = v.contentModificationDate else { safe = false; break }
                latest = max(latest, date)
            }
            guard safe, RecordingMaintenancePolicy.eligible(id: folder.lastPathComponent,
                lastModified: latest, now: now, days: days) else { continue }
            do { try fm.trashItem(at: folder, resultingItemURL: nil); moved += 1 }
            catch { failed += 1 }
        }
        return (moved, failed)
    }
}
#endif
