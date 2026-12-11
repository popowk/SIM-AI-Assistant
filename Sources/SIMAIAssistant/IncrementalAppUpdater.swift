#if os(macOS)
import Foundation
import CryptoKit
import AppKit
import SIMAICore

enum AppUpdateFailure: Error {
    case invalidManifest, invalidFile, invalidInstall, invalidSignature, network, releaseNotReady, installedNewer
    var message: String {
        switch self {
        case .invalidManifest: return "发行清单无效或不兼容"
        case .invalidFile: return "更新文件校验失败"
        case .invalidInstall: return "请先将 App 放到可写的应用程序目录"
        case .invalidSignature: return "完整 App 代码签名验证失败"
        case .network: return "更新下载失败"
        case .installedNewer: return "当前版本高于所选渠道，保留现有版本"
        case .releaseNotReady: return "发行清单尚未同步，无法确认最新版，请稍后重试"
        }
    }
}

enum IncrementalAppUpdater {
    private static let manifestSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    struct Prepared {
        let original: URL
        let workspace: URL
        let candidate: URL
        let downloadedFiles: Int
        let downloadedBytes: Int

        func discard() { try? FileManager.default.removeItem(at: workspace) }

        func scheduleReplacement() throws -> Process {
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            // Fixed script and separate argument values, no shell interpolation.
            // Keep the previous bundle for manual rollback. Restore it if the
            // replacement or initial open fails; never modify app data.
            helper.arguments = ["-c", """
            set -eu
            pid="$1"; app="$2"; fresh="$3"; backup="$4"
            n=0
            while kill -0 "$pid" 2>/dev/null; do
              sleep 1
              n=$((n+1))
              if [ "$n" -ge 60 ]; then exit 1; fi
            done
            [ -d "$app" ] && [ -d "$fresh" ] && [ ! -e "$backup" ]
            /bin/mv "$app" "$backup"
            if ! /bin/mv "$fresh" "$app"; then
              /bin/mv "$backup" "$app"
              /usr/bin/open -n "$app" || true
              exit 1
            fi
            if ! /usr/bin/open -n "$app"; then
              /bin/mv "$app" "$fresh"
              /bin/mv "$backup" "$app"
              /usr/bin/open -n "$app" || true
              exit 1
            fi
            """, "simai-update", String(ProcessInfo.processInfo.processIdentifier),
                original.path, candidate.path, workspace.appendingPathComponent("Previous.app").path]
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            do { try helper.run(); return helper }
            catch { discard(); throw error }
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

    private static func sameFile(_ url: URL, size: Int, hash: String) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              v.isRegularFile == true, v.isSymbolicLink == false, v.fileSize == size else { return false }
        return (try? digest(url)) == hash
    }

    // Cache is optional and never authoritative. Only the current official
    // manifest can authorize reuse; the staged and final copies are verified.
    private static func updateCacheDirectory() -> URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let root = base.appendingPathComponent("com.simai.assistant-update-blobs-v1", isDirectory: true)
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
                  let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            return root
        } catch { return nil }
    }

    private static func pruneCache(_ root: URL) {
        let fm = FileManager.default
        guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
              let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys:
                [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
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
            if modified < cutoff {
                try? fm.removeItem(at: file)
            } else {
                total += Int64(size)
                retained.append((file, Int64(size), modified))
            }
        }
        // At most 512 MiB of recognized cache files after maintenance.
        for (file, size, _) in retained.sorted(by: { $0.2 < $1.2 }) where total > 512 * 1024 * 1024 {
            // Another instance may be writing a temporary file; leave it alone
            // until it expires. Normal operation publishes only complete blobs.
            guard file.pathExtension == "bin" else { continue }
            if (try? fm.removeItem(at: file)) != nil { total -= size }
        }
    }

    private static func stageCachedBlob(_ blob: IncrementalUpdateManifest.Blob, root: URL, destination: URL) -> Bool {
        let fm = FileManager.default
        let file = root.appendingPathComponent(blob.hash + ".bin")
        guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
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

    private static func cacheVerifiedBlob(_ file: URL, blob: IncrementalUpdateManifest.Blob, root: URL) {
        let fm = FileManager.default
        guard !Task.isCancelled,
              root.resolvingSymlinksInPath().path == root.standardizedFileURL.path else { return }
        let destination = root.appendingPathComponent(blob.hash + ".bin")
        let temporary = root.appendingPathComponent("partial-" + UUID().uuidString + ".tmp")
        defer { try? fm.removeItem(at: temporary) }
        do {
            // Do not overwrite an existing cache entry. An invalid entry
            // can be removed only if it is a regular file, never a symlink.
            if fm.fileExists(atPath: destination.path) {
                if sameFile(destination, size: blob.size, hash: blob.hash) { return }
                guard !Task.isCancelled,
                      let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false else { return }
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: file, to: temporary)
            try Task.checkCancellation()
            try fm.moveItem(at: temporary, to: destination)
        } catch { /* Cache failure must not fail the update. */ }
    }

    private static func responseOK(_ response: URLResponse, mirror: Bool = false) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", let host = http.url?.host?.lowercased() else { return false }
        return (mirror && host == "git.wksite.cn") ||
            ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com",
             "github-releases.githubusercontent.com"].contains(host)
    }

    private static func uncachedRequest(_ url: URL) -> URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "simai_check", value: UUID().uuidString)]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        return request
    }

    private static func fetch(_ name: String, channel: UpdateChannel, freshManifest: Bool = false) async throws -> URL {
        let url = DownloadSource.official.assetBase(channel: channel).appendingPathComponent(name)
        var request = freshManifest ? uncachedRequest(url) :
            URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "GET"
        let session = freshManifest ? manifestSession : URLSession.shared
        let (file, response) = try await session.download(for: request)
        guard responseOK(response) else {
            try? FileManager.default.removeItem(at: file)
            throw AppUpdateFailure.network
        }
        return file
    }

    // A mirror must never supply the authoritative manifest. Try it only
    // for content-addressed blobs and verify each before accepting it.
    private static func fetchBlob(hash: String, length: Int, order: DownloadAttemptOrder) async throws -> (file: URL, endpoint: URL) {
        var lastError: Error = AppUpdateFailure.network
        for base in order.endpoints {
            try Task.checkCancellation()
            do {
                let request = URLRequest(url: base.appendingPathComponent("SIMAI-file-" + hash + ".bin"),
                    cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
                let (file, response) = try await URLSession.shared.download(for: request)
                guard responseOK(response, mirror: base.host == "git.wksite.cn"),
                      sameFile(file, size: length, hash: hash) else {
                    try? FileManager.default.removeItem(at: file)
                    throw AppUpdateFailure.invalidFile
                }
                return (file, base)
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }

    private static func advertisedManifest(channel: UpdateChannel) async throws -> UpdateReleaseCatalog.Candidate? {
        let (data, response) = try await manifestSession.data(for: uncachedRequest(channel.catalogURL))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == "api.github.com",
              data.count <= 1024 * 1024 else { throw AppUpdateFailure.network }
        guard let catalog = try? JSONDecoder().decode(UpdateReleaseCatalog.self, from: data) else {
            throw AppUpdateFailure.invalidManifest
        }
        return catalog.latestManifest
    }

    private static func loadManifest(_ candidate: UpdateReleaseCatalog.Candidate?, channel: UpdateChannel) async throws -> IncrementalUpdateManifest {
        let file = try await fetch(candidate?.name ?? "SIMAI-update-manifest.json", channel: channel, freshManifest: true)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 256 * 1024,
              let manifest = try? JSONDecoder().decode(IncrementalUpdateManifest.self, from: Data(contentsOf: file)),
              manifest.isValid else { throw AppUpdateFailure.invalidManifest }
        if let candidate, manifest.build != candidate.build { throw AppUpdateFailure.releaseNotReady }
        return manifest
    }

    private static func latestManifest(current: Int, channel: UpdateChannel) async throws -> IncrementalUpdateManifest? {
        var advertisedBuild = 0
        var lastError: Error = AppUpdateFailure.releaseNotReady
        for attempt in 0..<3 {
            try Task.checkCancellation()
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            do {
                let advertised = try? await advertisedManifest(channel: channel)
                if let advertised { advertisedBuild = max(advertisedBuild, advertised.build) }
                let manifest = try await loadManifest(advertised, channel: channel)
                if manifest.build < advertisedBuild {
                    throw AppUpdateFailure.releaseNotReady
                }
                if manifest.build > current { return manifest }
                // A single current-version response may come from an old CDN
                // edge; recheck with a fresh URL before reporting no update.
                if attempt == 2 {
                    if manifest.build < current { throw AppUpdateFailure.installedNewer }
                    return nil
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// A metadata-only check; no bundle workspace, payload or restart.
    static func checkAvailable(channel: UpdateChannel) async throws -> String? {
        guard Bundle.main.bundleIdentifier == "com.simai.assistant",
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let current = Int(build), current > 0 else { throw AppUpdateFailure.invalidInstall }
        guard let manifest = try await latestManifest(current: current, channel: channel) else { return nil }
        try Task.checkCancellation()
        return "v\(manifest.version) (Build \(manifest.build))"
    }

    struct Progress: Sendable {
        var version: String = ""
        var totalBytes: Int?
        var downloadedBytes: Int = 0
        var stage: String
    }

    static func prepare(source: DownloadSource = .official, channel: UpdateChannel = .stable, progress: @escaping @Sendable (Progress) async -> Void = { _ in }) async throws -> Prepared? {
        let fm = FileManager.default
        let original = Bundle.main.bundleURL.standardizedFileURL
        guard Bundle.main.bundleIdentifier == "com.simai.assistant",
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let current = Int(build), current > 0 else { throw AppUpdateFailure.invalidInstall }
        await progress(.init(stage: "正在检查发行版本…"))
        guard let manifest = try await latestManifest(current: current, channel: channel) else { return nil }
        try Task.checkCancellation()
        let version = "v\(manifest.version) (Build \(manifest.build))"
        await progress(.init(version: version, stage: "正在计算增量下载大小…"))
        guard original.pathExtension == "app",
              original.resolvingSymlinksInPath().path == original.path,
              !original.path.contains("/AppTranslocation/"),
              fm.isWritableFile(atPath: original.deletingLastPathComponent().path),
              fm.isWritableFile(atPath: original.path) else { throw AppUpdateFailure.invalidInstall }

        // Scan once for reusable content. A duplicate hash can be reused from
        // any validated destination path in the original bundle.
        var reusable: [String: URL] = [:]
        for entry in manifest.entries where entry.kind == "file" {
            try Task.checkCancellation()
            guard let hash = entry.sha256, let length = entry.size, reusable[hash] == nil else { continue }
            let old = original.appendingPathComponent(entry.path)
            if old.resolvingSymlinksInPath().path == old.path && sameFile(old, size: length, hash: hash) {
                reusable[hash] = old
            }
        }
        try Task.checkCancellation()
        let workspace = original.deletingLastPathComponent().appendingPathComponent(".SIMAI-update-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let candidate = workspace.appendingPathComponent("New.app", isDirectory: true)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: workspace) } }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        let cache = updateCacheDirectory()
        let cachedStage = workspace.appendingPathComponent("CachedBlobs", isDirectory: true)
        if let cache {
            pruneCache(cache)
            try fm.createDirectory(at: cachedStage, withIntermediateDirectories: false)
            for blob in manifest.missingBlobs(reusableHashes: Set(reusable.keys)) {
                try Task.checkCancellation()
                let destination = cachedStage.appendingPathComponent(blob.hash)
                if stageCachedBlob(blob, root: cache, destination: destination) {
                    reusable[blob.hash] = destination
                }
            }
        }
        defer { if let cache { pruneCache(cache) } }
        let missing = manifest.missingBlobs(reusableHashes: Set(reusable.keys))
        let totalBytes = missing.reduce(0) { $0 + $1.size }
        await progress(.init(version: version, totalBytes: totalBytes, stage: "准备增量更新…"))
        try Task.checkCancellation()
        var count = 0, bytes = 0
        // Reuse already verified content across different bundle paths.
        // Copy rather than hard-link: each destination owns its mode bits.
        var verifiedFiles: [String: URL] = [:]
        var downloadOrder = DownloadAttemptOrder(source.assetBases(channel: channel))
        // Stage unique missing blobs inside the private update workspace.
        // Probe one file first so a verified fallback can guide later batches.
        // Limit parallel work to three files, including verification.
        let staging = workspace.appendingPathComponent("Blobs", isDirectory: true)
        if !missing.isEmpty {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        }
        var offset = 0
        while offset < missing.count {
            try Task.checkCancellation()
            let end = min(missing.count, offset + (offset == 0 ? 1 : 3))
            let order = downloadOrder
            await progress(.init(version: version, totalBytes: totalBytes, downloadedBytes: bytes,
                                 stage: "正在下载增量文件…"))
            var verifiedFallback: URL?
            try await withThrowingTaskGroup(of: (IncrementalUpdateManifest.Blob, URL).self) { group in
                for blob in missing[offset..<end] {
                    group.addTask {
                        let result = try await fetchBlob(hash: blob.hash, length: blob.size, order: order)
                        defer { try? FileManager.default.removeItem(at: result.file) }
                        try Task.checkCancellation()
                        let destination = staging.appendingPathComponent(blob.hash)
                        try FileManager.default.moveItem(at: result.file, to: destination)
                        if let cache { cacheVerifiedBlob(destination, blob: blob, root: cache) }
                        return (blob, result.endpoint)
                    }
                }
                for try await (blob, endpoint) in group {
                    count += 1
                    bytes += blob.size
                    if endpoint != order.endpoints.first { verifiedFallback = endpoint }
                    await progress(.init(version: version, totalBytes: totalBytes, downloadedBytes: bytes,
                                         stage: "正在下载并校验增量文件…"))
                }
            }
            if let verifiedFallback { downloadOrder.verified(verifiedFallback) }
            offset = end
        }
        await progress(.init(version: version, totalBytes: totalBytes, downloadedBytes: bytes,
                             stage: "正在重组并校验应用…"))
        for entry in manifest.entries where entry.kind == "file" {
            try Task.checkCancellation()
            guard let hash = entry.sha256, let length = entry.size, let mode = entry.mode else {
                throw AppUpdateFailure.invalidManifest
            }
            let destination = candidate.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Never follow old-bundle symlinks to copy data outside the app.
            if let verified = verifiedFiles[hash] {
                try fm.copyItem(at: verified, to: destination)
            } else if let currentFile = reusable[hash] {
                try fm.copyItem(at: currentFile, to: destination)
            } else {
                // Move the verified staged blob into its first destination.
                // Further destinations reuse the independently checked copy.
                try fm.moveItem(at: staging.appendingPathComponent(hash), to: destination)
            }
            try Task.checkCancellation()
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: destination.path)
            guard sameFile(destination, size: length, hash: hash) else {
                try Task.checkCancellation()
                throw AppUpdateFailure.invalidFile
            }
            verifiedFiles[hash] = destination
        }
        if !missing.isEmpty { try fm.removeItem(at: staging) }
        if cache != nil { try fm.removeItem(at: cachedStage) }
        for entry in manifest.entries where entry.kind == "symlink" {
            try Task.checkCancellation()
            guard let target = entry.target else { throw AppUpdateFailure.invalidManifest }
            let destination = candidate.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: target)
        }
        guard let plist = NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist")),
              plist["CFBundleIdentifier"] as? String == manifest.bundleIdentifier,
              plist["CFBundleShortVersionString"] as? String == manifest.version,
              plist["CFBundleVersion"] as? String == String(manifest.build),
              plist["CFBundleExecutable"] as? String == "SIMAIAssistant" else { throw AppUpdateFailure.invalidManifest }
        try Task.checkCancellation()
        await progress(.init(version: version, totalBytes: totalBytes, downloadedBytes: bytes, stage: "正在校验完整应用签名…"))
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", candidate.path]
        verify.standardOutput = FileHandle.nullDevice; verify.standardError = FileHandle.nullDevice
        try verify.run(); verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw AppUpdateFailure.invalidSignature }
        try Task.checkCancellation()
        let marker = UpdateBackupMaintenance.Marker(originalPath: original.path, previousBuild: current,
            installedBuild: manifest.build, created: Date())
        try JSONEncoder().encode(marker).write(to: workspace.appendingPathComponent("owner.json"), options: .atomic)
        try Task.checkCancellation()
        keep = true
        return Prepared(original: original, workspace: workspace, candidate: candidate,
                        downloadedFiles: count, downloadedBytes: bytes)
    }
}
#endif
