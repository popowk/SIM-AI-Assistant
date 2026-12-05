import Foundation
import XCTest
@testable import SIMAICore

final class CallRecordDeletionPolicyTests: XCTestCase {
    private func withRoot(_ body: (URL, String, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let id = UUID().uuidString
        let archive = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("text".utf8).write(to: archive.appendingPathComponent("transcript.txt"))
        try Data([0]).write(to: archive.appendingPathComponent("mixed.wav"))
        try body(root, id, archive)
    }

    func testOnlySelectedCompleteArchive() throws {
        try withRoot { root, id, archive in
            XCTAssertEqual(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: Date()), [archive])
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: "../other", checkpointBefore: Date()))
            try Data().write(to: archive.appendingPathComponent("unrelated.txt"))
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: Date()))
        }
    }

    func testRejectsSymlinkAndIncompleteArchive() throws {
        try withRoot { root, id, archive in
            let fm = FileManager.default
            try fm.removeItem(at: archive.appendingPathComponent("mixed.wav"))
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: Date()))
            try fm.createSymbolicLink(at: archive.appendingPathComponent("mixed.wav"),
                                      withDestinationURL: archive.appendingPathComponent("transcript.txt"))
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: Date()))
        }
    }

    func testRecoveredArchiveAndMatchingHistoricalCheckpoint() throws {
        try withRoot { root, id, archive in
            let fm = FileManager.default
            try fm.removeItem(at: archive.appendingPathComponent("mixed.wav"))
            try Data([0]).write(to: archive.appendingPathComponent("caller.wav"))
            try Data(#"{"recoveredEmergency":true}"#.utf8).write(to: archive.appendingPathComponent("recording-info.json"))
            let checkpoint = root.appendingPathComponent("未完成-" + id, isDirectory: true)
            try fm.createDirectory(at: checkpoint, withIntermediateDirectories: false)
            try Data([0]).write(to: checkpoint.appendingPathComponent("caller-0001.wav"))
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: .distantPast))
            XCTAssertEqual(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: .distantFuture), [checkpoint, archive])
            try Data([0]).write(to: checkpoint.appendingPathComponent("other.wav"))
            XCTAssertNil(CallRecordDeletionPolicy.targets(root: root, id: id, checkpointBefore: .distantFuture))
        }
    }
}
