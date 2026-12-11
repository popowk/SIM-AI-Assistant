import Foundation

/// All disk events are sanitized before they are written. OSLog is a secondary sink in the UI target.

public enum LogCleanupError: Error {
    case invalidRetentionDays
    case invalidManagedFile
}

public struct LogCleanupSummary: Equatable {
    public let fileCount: Int
    public let totalBytes: Int64

    public init(fileCount: Int, totalBytes: Int64) {
        self.fileCount = fileCount
        self.totalBytes = totalBytes
    }
}

// All access to managed log files is serialized by lock; configuration is immutable.
public final class LogStore: @unchecked Sendable {
    public let directory: URL
    private let manager: FileManager
    private let lock = NSLock()
    public let maxAgeDays: Int
    public let maxTotalBytes: Int64
    private var remainingBytes: Int64?
    private var bytesSinceScan: Int64 = 0
    private var lastScanUptime: TimeInterval?
    private var directoryReady: Bool

    public init(directory: URL, maxAgeDays: Int = 14, maxTotalBytes: Int64 = 50 * 1024 * 1024,
                manager: FileManager = .default) throws {
        self.directory = directory; self.maxAgeDays = maxAgeDays
        self.maxTotalBytes = maxTotalBytes; self.manager = manager
        self.directoryReady = true
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try prune()
    }

    /// Creates a usable store without requiring disk access during app startup.
    /// The directory is created on the first append; if that also fails, the
    /// caller receives a normal write error instead of crashing initialization.
    public init(deferredDirectory directory: URL, maxAgeDays: Int = 14,
                maxTotalBytes: Int64 = 50 * 1024 * 1024, manager: FileManager = .default) {
        self.directory = directory; self.maxAgeDays = maxAgeDays
        self.maxTotalBytes = maxTotalBytes; self.manager = manager
        self.directoryReady = false
    }

    @discardableResult
    public func append(_ event: DiagnosticEvent) throws -> DiagnosticEvent {
        let safe = event.sanitized()
        lock.lock(); defer { lock.unlock() }
        if !directoryReady {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            directoryReady = true
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(safe)
        data.append(0x0A)
        let name = "events-\(Self.dayFormatter.string(from: safe.timestamp)).jsonl"
        let file = directory.appendingPathComponent(name)
        do {
            // Refuse unexpected symlinks or directories at a managed log path.
            if let attrs = try? manager.attributesOfItem(atPath: file.path) {
                guard attrs[.type] as? FileAttributeType == .typeRegular else {
                    throw LogCleanupError.invalidManagedFile
                }
                let stream = try FileHandle(forWritingTo: file)
                defer { try? stream.close() }
                try stream.seekToEnd()
                try stream.write(contentsOf: data)
            } else {
                try data.write(to: file, options: .atomic)
            }
            try accountForAppend(Int64(data.count))
        } catch {
            // A failed append or prune may have changed the directory.
            remainingBytes = nil
            throw error
        }
        return safe
    }

    public func readRecent(limit: Int = 200) throws -> [DiagnosticEvent] {
        lock.lock(); defer { lock.unlock() }
        guard limit > 0 else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let urls = try logFiles().sorted { $0.lastPathComponent > $1.lastPathComponent }
        var collected: [DiagnosticEvent] = []
        for file in urls {
            let stream = try FileHandle(forReadingFrom: file)
            defer { try? stream.close() }
            var offset = try stream.seekToEnd()
            var suffix = Data()
            // Read only the tail needed for this query, including records
            // whose UTF-8 bytes or newline fall across a chunk boundary.
            while offset > 0 {
                let length = Int(min(offset, 64 * 1024))
                offset -= UInt64(length)
                try stream.seek(toOffset: offset)
                guard let chunk = try stream.read(upToCount: length), chunk.count == length else {
                    throw CocoaError(.fileReadUnknown)
                }
                var combined = chunk
                combined.append(suffix)
                let lines = combined.split(separator: 0x0A, omittingEmptySubsequences: false)
                for line in lines.dropFirst().reversed() where !line.isEmpty {
                    if let event = try? decoder.decode(DiagnosticEvent.self, from: Data(line)) {
                        collected.append(event.sanitized())
                    }
                    if collected.count >= limit { return collected }
                }
                suffix = lines.first.map { Data($0) } ?? Data()
            }
            if !suffix.isEmpty,
               let event = try? decoder.decode(DiagnosticEvent.self, from: suffix) {
                collected.append(event.sanitized())
            }
            if collected.count >= limit { return collected }
        }
        return collected
    }

    public func readAllSafeLines() throws -> String {
        // Copy a coherent view of the current logs under the lock. Decode
        // and sanitize outside it so a concurrent call event can be appended.
        // Snapshot bytes rather than decoding a whole day as UTF-8: a
        // damaged line must not prevent exporting the other valid events.
        let snapshots: [Data] = try {
            lock.lock(); defer { lock.unlock() }
            return try logFiles().sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                .map { try Data(contentsOf: $0) }
        }()
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var result = ""
        for snapshot in snapshots {
            for line in snapshot.split(separator: 0x0A) {
                guard let decoded = try? decoder.decode(DiagnosticEvent.self, from: Data(line)),
                      let data = try? encoder.encode(decoded.sanitized()),
                      let string = String(data: data, encoding: .utf8) else { continue }
                result += string + "\n"
            }
        }
        return result
    }


    /// Only removes events-YYYYMMDD.jsonl files strictly older than the cutoff UTC day.
    /// Today and the requested retention window are always preserved.
    public func previewCleanup(olderThanDays days: Int, referenceDate: Date = Date()) throws -> LogCleanupSummary {
        guard (1...3650).contains(days) else { throw LogCleanupError.invalidRetentionDays }
        lock.lock(); defer { lock.unlock() }
        let files = try cleanupCandidates(days: days, referenceDate: referenceDate)
        return try summarize(files)
    }

    public func cleanup(olderThanDays days: Int, referenceDate: Date = Date()) throws -> LogCleanupSummary {
        guard (1...3650).contains(days) else { throw LogCleanupError.invalidRetentionDays }
        lock.lock(); defer { lock.unlock() }
        defer { remainingBytes = nil }
        let files = try cleanupCandidates(days: days, referenceDate: referenceDate)
        let summary = try summarize(files)
        for file in files {
            try manager.removeItem(at: file)
        }
        return summary
    }


    /// Wipes ALL of this application's local JSONL diagnostic days, including today.
    /// Does not and cannot remove entries from macOS unified OSLog.
    public func previewAllLogs() throws -> LogCleanupSummary {
        lock.lock(); defer { lock.unlock() }
        return try summarize(try logFiles())
    }

    public func clearAllLogs() throws -> LogCleanupSummary {
        lock.lock(); defer { lock.unlock() }
        defer { remainingBytes = nil }
        let files = try logFiles()
        let summary = try summarize(files)
        for file in files {
            try manager.removeItem(at: file)
        }
        return summary
    }

    private func summarize(_ files: [URL]) throws -> LogCleanupSummary {
        var bytes: Int64 = 0
        for file in files {
            let attributes = try manager.attributesOfItem(atPath: file.path)
            bytes += (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        return LogCleanupSummary(fileCount: files.count, totalBytes: bytes)
    }

    private func cleanupCandidates(days: Int, referenceDate: Date) throws -> [URL] {
        // Log filenames are UTC calendar days. Deliberately keep the cutoff day too,
        // avoiding deletion of a currently-written file and incomplete calendar days.
        let cutoff = Self.dayFormatter.string(from:
            referenceDate.addingTimeInterval(-Double(days) * 86_400))
        return try logFiles().filter { file in
            let day = file.deletingPathExtension().lastPathComponent.dropFirst("events-".count)
            return String(day) < cutoff
        }
    }

    public func prune(referenceDate: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        try pruneUnlocked(referenceDate: referenceDate)
    }

    private func accountForAppend(_ bytes: Int64) throws {
        let now = ProcessInfo.processInfo.systemUptime
        // Writes made by this store count immediately against the cap. A
        // periodic scan also reconciles external file changes and age expiry.
        if let remaining = remainingBytes, let last = lastScanUptime,
           bytes <= remaining, bytesSinceScan < 1_048_576,
           now >= last, now - last < 60 {
            remainingBytes = remaining - bytes
            bytesSinceScan += bytes
        } else {
            try pruneUnlocked()
        }
    }

    private func pruneUnlocked(referenceDate: Date = Date()) throws {
        remainingBytes = nil
        let threshold = referenceDate.addingTimeInterval(-Double(maxAgeDays) * 86_400)
        var retained: [(url: URL, modified: Date, bytes: Int64)] = []
        var total: Int64 = 0
        // One metadata read per file; sorting no longer performs disk I/O.
        for file in try logFiles() {
            let attrs = try manager.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { continue }
            let modified = attrs[.modificationDate] as? Date ?? .distantPast
            if modified < threshold {
                try manager.removeItem(at: file)
                continue
            }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            retained.append((file, modified, size))
            total += size
        }
        if total > maxTotalBytes {
            retained.sort {
                if $0.modified == $1.modified {
                    return $0.url.lastPathComponent < $1.url.lastPathComponent
                }
                return $0.modified < $1.modified
            }
            for file in retained where total > maxTotalBytes {
                try manager.removeItem(at: file.url)
                total -= file.bytes
            }
        }
        remainingBytes = max(0, maxTotalBytes - total)
        bytesSinceScan = 0
        lastScanUptime = ProcessInfo.processInfo.systemUptime
    }

    private func logFiles() throws -> [URL] {
        guard directoryReady else { return [] }
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .filter { url in
                guard url.pathExtension == "jsonl" else { return false }
                let stem = url.deletingPathExtension().lastPathComponent
                guard stem.hasPrefix("events-") else { return false }
                let day = stem.dropFirst("events-".count)
                guard day.count == 8, day.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
