import Foundation
import XCTest
@testable import SIMAICore

final class LogStoreConcurrencyTests: XCTestCase {
    func testSnapshotAndConcurrentAppendPreserveValidEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LogStore(directory: directory)
        try store.append(DiagnosticEvent(sessionID: "test", level: .info, module: .system,
                                         message: "initial"))
        async let snapshot: String = Task.detached {
            try store.readAllSafeLines()
        }.value
        async let writer: Void = Task.detached {
            for index in 0..<32 {
                try store.append(DiagnosticEvent(sessionID: "test", level: .info, module: .system,
                                                 message: "event-\(index)"))
            }
        }.value
        let (lines, _) = try await (snapshot, writer)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let parsed = try lines.split(separator: "\n").map {
            try decoder.decode(DiagnosticEvent.self, from: Data($0.utf8))
        }
        XCTAssertTrue((1...33).contains(parsed.count))
        XCTAssertEqual(parsed.first?.message, "initial")
        XCTAssertEqual(try store.readRecent(limit: 100).count, 33)
        XCTAssertEqual(try store.readAllSafeLines().split(separator: "\n").count, 33)
    }
}
