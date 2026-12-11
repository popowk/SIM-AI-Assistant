import Foundation
import XCTest
@testable import SIMAICore

final class LogRotationBudgetTests: XCTestCase {
    private func event(_ message: String) -> DiagnosticEvent {
        DiagnosticEvent(sessionID: "rotation-test", level: .info, module: .system, message: message)
    }

    func testDeferredDirectoryCreatesOnFirstAppendWithoutThrowingAtInitialization() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LogStore(deferredDirectory: directory)

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(try store.readRecent().isEmpty)
        try store.append(event("first deferred write"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try store.readRecent().map(\.message), ["first deferred write"])
    }

    func testDeferredDirectoryFailureIsReportedOnAppendInsteadOfInitializationCrash() throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: blocker) }
        try Data("not a directory".utf8).write(to: blocker)

        let store = LogStore(deferredDirectory: blocker.appendingPathComponent("logs"))
        XCTAssertThrowsError(try store.append(event("write should fail safely")))
    }

    func testAppendRespectsConfiguredByteCap() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cap: Int64 = 1800
        let store = try LogStore(directory: directory, maxTotalBytes: cap)
        for index in 0..<30 {
            try store.append(event("entry-\(index)"))
            XCTAssertLessThanOrEqual(try store.previewAllLogs().totalBytes, cap)
        }
    }

    func testCleanupReconcilesBudgetOnNextWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory, maxTotalBytes: 2000)
        try store.append(event("initial"))
        try store.clearAllLogs()
        try store.append(event("after cleanup"))
        XCTAssertEqual(try store.readRecent().map(\.message), ["after cleanup"])
        XCTAssertEqual(try store.readRecent(limit: 0), [])
    }

    func testRecentReadsAcrossChunksAndSkipsInvalidLines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Write more than two read chunks, including multibyte characters
        // and a malformed final line without a trailing newline.
        var data = Data()
        for index in 0..<1000 {
            data.append(try encoder.encode(event("记录-\(index)")))
            data.append(0x0A)
        }
        XCTAssertGreaterThan(data.count, 2 * 64 * 1024)
        data.append(contentsOf: [0xFF, 0xFE])
        let file = directory.appendingPathComponent("events-20261211.jsonl")
        try data.write(to: file)
        XCTAssertEqual(try store.readRecent(limit: 3).map(\.message),
                       ["记录-999", "记录-998", "记录-997"])
        let messages = try store.readRecent(limit: 1001).map(\.message)
        XCTAssertEqual(messages, (0..<1000).reversed().map { "记录-\($0)" })

        // A valid last line may also be missing its newline.
        data = try encoder.encode(event("完整末行"))
        try data.write(to: file)
        XCTAssertEqual(try store.readRecent(limit: 1).map(\.message), ["完整末行"])
    }

    func testExportSkipsDamagedUTF8AndPreservesChronologicalOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let first = event("第一条")
        let second = event("第二条")
        let third = event("第三条")
        var damaged = try encoder.encode(first)
        damaged.append(contentsOf: [0x0A, 0xFF, 0xFE, 0x0A])
        damaged.append(try encoder.encode(second))
        try damaged.write(to: directory.appendingPathComponent("events-20261210.jsonl"))
        try encoder.encode(third).write(to: directory.appendingPathComponent("events-20261211.jsonl"))

        let exported = try store.readAllSafeLines()
        let events = try exported.split(separator: "\n").map {
            try decoder.decode(DiagnosticEvent.self, from: Data($0.utf8))
        }
        XCTAssertEqual(events.map(\.id), [first.id, second.id, third.id])
        XCTAssertEqual(events.map(\.message), ["第一条", "第二条", "第三条"])
        XCTAssertTrue(exported.hasSuffix("\n"))
        XCTAssertEqual(try store.readRecent(limit: 3).map(\.id), [third.id, second.id, first.id])
    }

    func testPrunePreservesUnrelatedFilesAndSymbolicLinks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory, maxTotalBytes: 1)
        let unrelated = directory.appendingPathComponent("events-not-a-date.jsonl")
        let link = directory.appendingPathComponent("events-20200101.jsonl")
        try Data("preserve".utf8).write(to: unrelated)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)
        try store.prune()
        XCTAssertEqual(try String(contentsOf: unrelated, encoding: .utf8), "preserve")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), unrelated.path)
        XCTAssertEqual(try store.previewAllLogs().fileCount, 0)
    }

    func testAppendRefusesSymbolicLinkAtCurrentLogPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory)
        let item = event("must not write through link")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let link = directory.appendingPathComponent("events-\(formatter.string(from: item.timestamp)).jsonl")
        let target = directory.appendingPathComponent("unrelated.txt")
        try Data("unchanged".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try store.append(item))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "unchanged")
    }
}
