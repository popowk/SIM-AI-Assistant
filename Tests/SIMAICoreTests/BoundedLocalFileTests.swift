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
