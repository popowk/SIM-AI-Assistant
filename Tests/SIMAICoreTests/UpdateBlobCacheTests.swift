#if canImport(CryptoKit)
import Foundation
import CryptoKit
import XCTest
@testable import SIMAICore

final class UpdateBlobCacheTests: XCTestCase {
    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try body(root, cache)
    }

    private func blob(_ data: Data) -> IncrementalUpdateManifest.Blob {
        .init(hash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), size: data.count)
    }

    func testReuseAndRejectDamagedBlob() throws {
        try fixture { root, cache in
            let data = Data("verified payload".utf8)
            let item = blob(data)
            let source = root.appendingPathComponent("source")
            let staged = root.appendingPathComponent("staged")
            let cached = cache.appendingPathComponent(item.hash + ".bin")
            try data.write(to: source)
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertTrue(UpdateBlobCache.stage(item, root: cache, destination: staged))
            XCTAssertEqual(try Data(contentsOf: staged), data)
            try FileManager.default.removeItem(at: staged)
            try Data(repeating: 0, count: data.count).write(to: cached)
            XCTAssertFalse(UpdateBlobCache.stage(item, root: cache, destination: staged))
            XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertTrue(UpdateBlobCache.stage(item, root: cache, destination: staged))
        }
    }

    func testInvalidSourceAndSymlinkAreNotAccepted() throws {
        try fixture { root, cache in
            let item = blob(Data("right".utf8))
            let source = root.appendingPathComponent("source")
            let cached = cache.appendingPathComponent(item.hash + ".bin")
            let staged = root.appendingPathComponent("staged")
            try Data("wrong".utf8).write(to: source)
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cached.path))
            try Data("right".utf8).write(to: source)
            try FileManager.default.createSymbolicLink(at: cached, withDestinationURL: source)
            XCTAssertFalse(UpdateBlobCache.stage(item, root: cache, destination: staged))
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: cached.path), source.path)
        }
    }

    func testNewAndReusedCacheEntriesDoNotInheritOldSourceAge() throws {
        try fixture { root, cache in
            let fm = FileManager.default
            let data = Data("verified old source".utf8)
            let item = blob(data)
            let source = root.appendingPathComponent("source")
            let cached = cache.appendingPathComponent(item.hash + ".bin")
            let now = Date()
            let stale = now.addingTimeInterval(-8 * 86400)
            try data.write(to: source)
            try fm.setAttributes([.modificationDate: stale], ofItemAtPath: source.path)
            UpdateBlobCache.store(source, blob: item, root: cache)
            UpdateBlobCache.prune(cache, now: now)
            XCTAssertTrue(UpdateBlobCache.sameFile(cached, size: item.size, hash: item.hash))
            try fm.setAttributes([.modificationDate: stale], ofItemAtPath: cached.path)
            UpdateBlobCache.store(source, blob: item, root: cache)
            UpdateBlobCache.prune(cache, now: now)
            XCTAssertTrue(UpdateBlobCache.sameFile(cached, size: item.size, hash: item.hash))
        }
    }

    func testStageNeverDeletesExistingDestination() throws {
        try fixture { root, cache in
            let fm = FileManager.default
            let data = Data("verified payload".utf8)
            let item = blob(data)
            let source = root.appendingPathComponent("source")
            let staged = root.appendingPathComponent("staged")
            let original = Data("existing file".utf8)
            try data.write(to: source)
            UpdateBlobCache.store(source, blob: item, root: cache)
            try original.write(to: staged)
            XCTAssertFalse(UpdateBlobCache.stage(item, root: cache, destination: staged))
            XCTAssertEqual(try Data(contentsOf: staged), original)
            try fm.removeItem(at: staged)
            let missing = root.appendingPathComponent("missing")
            try fm.createSymbolicLink(at: staged, withDestinationURL: missing)
            XCTAssertFalse(UpdateBlobCache.stage(item, root: cache, destination: staged))
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: staged.path), missing.path)
            XCTAssertFalse(fm.fileExists(atPath: missing.path))
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".cache-stage-") })
        }
    }

    func testInvalidReplacementDoesNotRemoveExistingCacheFile() throws {
        try fixture { root, cache in
            let expected = Data("right".utf8)
            let item = blob(expected)
            let source = root.appendingPathComponent("source")
            let cached = cache.appendingPathComponent(item.hash + ".bin")
            let damaged = Data("wrong".utf8)
            try damaged.write(to: cached)
            try damaged.write(to: source)
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertEqual(try Data(contentsOf: cached), damaged)
            try expected.write(to: source)
            UpdateBlobCache.store(source, blob: item, root: cache)
            XCTAssertEqual(try Data(contentsOf: cached), expected)
        }
    }

    func testPruneOnlyManagedFilesAndOldestFirst() throws {
        try fixture { root, cache in
            let fm = FileManager.default
            let now = Date()
            let old = cache.appendingPathComponent(String(repeating: "a", count: 64) + ".bin")
            let recent = cache.appendingPathComponent(String(repeating: "b", count: 64) + ".bin")
            let newest = cache.appendingPathComponent(String(repeating: "c", count: 64) + ".bin")
            let unrelated = cache.appendingPathComponent("keep.txt")
            let link = cache.appendingPathComponent(String(repeating: "d", count: 64) + ".bin")
            for (file, age) in [(old, 8 * 86400.0), (recent, 60.0), (newest, 0.0), (unrelated, 8 * 86400.0)] {
                try Data(repeating: 1, count: 8).write(to: file)
                try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
            }
            try fm.createSymbolicLink(at: link, withDestinationURL: unrelated)
            UpdateBlobCache.prune(cache, now: now, maxBytes: 8)
            XCTAssertFalse(fm.fileExists(atPath: old.path))
            XCTAssertFalse(fm.fileExists(atPath: recent.path))
            XCTAssertTrue(fm.fileExists(atPath: newest.path))
            XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), unrelated.path)
        }
    }
}
#endif
