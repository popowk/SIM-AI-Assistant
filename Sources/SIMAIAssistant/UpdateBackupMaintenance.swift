#if os(macOS)
import Foundation

/// Only retire backups explicitly marked by our installer. Keep the two
/// newest and everything younger than seven days. Never touch legacy or
/// interrupted-update directories, and move eligible items to Trash.
enum UpdateBackupMaintenance {
    struct Marker: Codable {
        let originalPath: String
        let previousBuild: Int
        let installedBuild: Int
        let created: Date
    }
    static func moveExpiredToTrash() -> Int {
        let fm = FileManager.default
        let original = Bundle.main.bundleURL.standardizedFileURL
        guard original.pathExtension == "app", original.resolvingSymlinksInPath().path == original.path,
              Bundle.main.bundleIdentifier == "com.simai.assistant",
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let current = Int(build), current > 0 else { return 0 }
        let parent = original.deletingLastPathComponent()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        guard let dirs = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: Array(keys)) else { return 0 }
        let prefix = ".SIMAI-update-"
        var eligible: [(URL, Marker)] = []
        for dir in dirs {
            let name = dir.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let values = try? dir.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false,
                  let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)),
                  Set(children.map(\.lastPathComponent)) == Set(["Previous.app", "owner.json"]) else { continue }
            let markerURL = dir.appendingPathComponent("owner.json")
            let previous = dir.appendingPathComponent("Previous.app")
            guard let markerValues = try? markerURL.resourceValues(forKeys: keys),
                  markerValues.isRegularFile == true, markerValues.isSymbolicLink == false,
                  let size = markerValues.fileSize, (1...8192).contains(size),
                  let data = try? Data(contentsOf: markerURL),
                  let marker = try? JSONDecoder().decode(Marker.self, from: data),
                  marker.originalPath == original.path, marker.previousBuild > 0,
                  marker.previousBuild < marker.installedBuild, marker.installedBuild <= current,
                  let v = try? previous.resourceValues(forKeys: keys),
                  v.isDirectory == true, v.isSymbolicLink == false,
                  let plist = Bundle(url: previous),
                  plist.bundleIdentifier == "com.simai.assistant",
                  plist.object(forInfoDictionaryKey: "CFBundleVersion") as? String == String(marker.previousBuild) else { continue }
            eligible.append((dir, marker))
        }
        let sorted = eligible.sorted { $0.1.created > $1.1.created }
        var moved = 0
        for (dir, marker) in sorted.dropFirst(2) where Date().timeIntervalSince(marker.created) >= 7 * 86400 {
            do { try fm.trashItem(at: dir, resultingItemURL: nil); moved += 1 } catch { continue }
        }
        return moved
    }
}
#endif
