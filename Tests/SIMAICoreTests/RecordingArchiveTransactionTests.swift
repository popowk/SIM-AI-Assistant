import Foundation
import XCTest
@testable import SIMAICore

final class RecordingArchiveTransactionTests: XCTestCase {
    private let names = ["caller.wav", "assistant.wav", "mixed.wav", "transcript.txt", "recording-info.json"]

    func testCompleteArchiveAppearsOnlyAfterAllFilesWritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let target = root.appendingPathComponent(id)
        try RecordingArchiveTransaction.publish(root: root, id: id) { stage in
            for name in names {
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
                try Data(name.utf8).write(to: stage.appendingPathComponent(name))
            }
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: target.path)), Set(names))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [id])
    }

    func testInterruptedWriteKeepsCheckpointAndDoesNotBlockRecovery() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let id = UUID().uuidString
        let checkpoint = root.appendingPathComponent("未完成-" + id)
        try fm.createDirectory(at: checkpoint, withIntermediateDirectories: true)
        XCTAssertThrowsError(try RecordingArchiveTransaction.publish(root: root, id: id) { stage in
            try Data([1]).write(to: stage.appendingPathComponent("caller.wav"))
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [checkpoint.lastPathComponent])
        XCTAssertThrowsError(try RecordingArchiveTransaction.publish(root: root, id: id) { stage in
            try Data([1]).write(to: stage.appendingPathComponent("transcript.txt"))
        })
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [checkpoint.lastPathComponent])
    }

    func testExistingArchiveIsNeverOverwritten() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let id = UUID().uuidString
        let target = root.appendingPathComponent(id)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let original = target.appendingPathComponent("transcript.txt")
        try Data("original".utf8).write(to: original)
        XCTAssertThrowsError(try RecordingArchiveTransaction.publish(root: root, id: id) { _ in
            XCTFail("must not write when target exists")
        })
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
    }

    func testPCMClippingUnequalChannelsAndEmptyInput() {
        func pcm(_ samples: [Int16]) -> Data {
            Data(samples.flatMap { value -> [UInt8] in
                let bits = UInt16(bitPattern: value)
                return [UInt8(truncatingIfNeeded: bits), UInt8(truncatingIfNeeded: bits >> 8)]
            })
        }
        XCTAssertEqual(RecordingPCMMixer.mix(pcm([30000, -30000, 100, -7]), pcm([10000, -10000, -25])),
                       pcm([32767, -32768, 75, -7]))
        XCTAssertEqual(RecordingPCMMixer.mix(Data(), pcm([123])), pcm([123]))
        XCTAssertEqual(RecordingPCMMixer.mix(Data(), Data()), Data())
        XCTAssertEqual(RecordingPCMMixer.mix(Data([1]), Data([2, 0])), Data([2, 0]))
    }
}
