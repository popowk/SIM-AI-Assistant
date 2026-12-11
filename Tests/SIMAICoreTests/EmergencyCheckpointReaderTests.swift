import Foundation
import XCTest
@testable import SIMAICore

final class EmergencyCheckpointReaderTests: XCTestCase {
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try body(folder)
    }

    private func chunk(_ count: Int, byte: UInt8) -> Data {
        var header = Data([82,73,70,70,0,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
            1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,0,0,0,0])
        for i in 0..<4 {
            header[4+i] = UInt8(truncatingIfNeeded: (count+36) >> (i*8))
            header[40+i] = UInt8(truncatingIfNeeded: count >> (i*8))
        }
        header.append(Data(repeating: byte, count: count))
        return header
    }

    func testSingleChannelAndFinderMetadataKeepExactPCM() throws {
        try withFolder { folder in
            try chunk(32000, byte: 1).write(to: folder.appendingPathComponent("assistant-0001.wav"))
            try chunk(640, byte: 2).write(to: folder.appendingPathComponent("assistant-0002.wav"))
            try Data([0]).write(to: folder.appendingPathComponent(".DS_Store"))
            let result = try XCTUnwrap(EmergencyCheckpointReader.read(folder, before: .distantFuture))
            XCTAssertNil(result["caller"])
            XCTAssertEqual(result["assistant"], Data(repeating: 1, count: 32000) + Data(repeating: 2, count: 640))
        }
    }

    func testRejectsGapAndShortInteriorChunk() throws {
        try withFolder { folder in
            try chunk(640, byte: 1).write(to: folder.appendingPathComponent("caller-0001.wav"))
            let third = folder.appendingPathComponent("caller-0003.wav")
            try chunk(640, byte: 2).write(to: third)
            XCTAssertNil(try EmergencyCheckpointReader.read(folder, before: .distantFuture))
            try FileManager.default.moveItem(at: third, to: folder.appendingPathComponent("caller-0002.wav"))
            XCTAssertNil(try EmergencyCheckpointReader.read(folder, before: .distantFuture))
        }
    }

    func testRejectsRecentUnknownAndSymlinkedFiles() throws {
        try withFolder { folder in
            let audio = folder.appendingPathComponent("caller-0001.wav")
            try chunk(640, byte: 1).write(to: audio)
            XCTAssertNil(try EmergencyCheckpointReader.read(folder, before: .distantPast))
            let extra = folder.appendingPathComponent("unknown.txt")
            try Data().write(to: extra)
            XCTAssertNil(try EmergencyCheckpointReader.read(folder, before: .distantFuture))
            try FileManager.default.removeItem(at: extra)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(".DS_Store"), withDestinationURL: audio)
            XCTAssertNil(try EmergencyCheckpointReader.read(folder, before: .distantFuture))
        }
    }
}
