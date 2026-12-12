import Foundation
import XCTest
@testable import SIMAICore

final class BoundedLocalFileTests: XCTestCase {
    func testReadsOnlyRegularFilesWithinBudget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("text")
        let bytes = Data(repeating: 42, count: 70_000)
        try bytes.write(to: file)
        XCTAssertEqual(BoundedLocalFile.read(file, limit: bytes.count), bytes)
        XCTAssertNil(BoundedLocalFile.read(file, limit: bytes.count - 1))
        XCTAssertNil(BoundedLocalFile.read(file, limit: -1))
        XCTAssertNil(BoundedLocalFile.read(root, limit: bytes.count))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(BoundedLocalFile.read(link, limit: bytes.count))
    }

    func testDirectoryEnumerationDoesNotFollowSymbolicLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let queue = root.appendingPathComponent("queue")
        try fm.createDirectory(at: queue, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let regular = queue.appendingPathComponent("record.json")
        try Data("record".utf8).write(to: regular)
        try Data().write(to: queue.appendingPathComponent("other.txt"))
        try fm.createDirectory(at: queue.appendingPathComponent("folder.json"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: queue.appendingPathComponent("link.json"), withDestinationURL: regular)
        let redirected = root.appendingPathComponent("redirected")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: queue)
        XCTAssertEqual(BoundedLocalFile.regularFiles(in: queue, pathExtension: "json").map(\.lastPathComponent), ["record.json"])
        XCTAssertFalse(BoundedLocalFile.isRealDirectory(redirected))
        XCTAssertTrue(BoundedLocalFile.regularFiles(in: redirected, pathExtension: "json").isEmpty)
        XCTAssertTrue(BoundedLocalFile.regularFiles(in: root.appendingPathComponent("absent"), pathExtension: "json").isEmpty)
    }

    func testEmptyAndMissingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("empty")
        try Data().write(to: file)
        XCTAssertEqual(BoundedLocalFile.read(file, limit: 0), Data())
        XCTAssertNil(BoundedLocalFile.read(root.appendingPathComponent("missing"), limit: 10))
    }
}
