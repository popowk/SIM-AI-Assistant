import Foundation
import XCTest
@testable import SIMAICore

final class IncrementalUpdateManifestTests: XCTestCase {
    private func manifest(extra: [[String: Any]] = []) throws -> IncrementalUpdateManifest {
        let hash = String(repeating: "a", count: 64)
        let paths = ["Contents/Info.plist", "Contents/MacOS/SIMAIAssistant", "Contents/_CodeSignature/CodeResources"]
        let files: [[String: Any]] = paths.map { ["path": $0, "kind": "file",
            "sha256": hash, "size": 12, "mode": 493] }
        let data = try JSONSerialization.data(withJSONObject: ["schema": 1, "bundleIdentifier": "com.simai.assistant",
            "architecture": "arm64", "build": 95, "version": "0.4.78", "entries": files + extra])
        return try JSONDecoder().decode(IncrementalUpdateManifest.self, from: data)
    }
    func testRejectTraversalAndCaseCollision() throws {
        XCTAssertTrue(try manifest().isValid)
        for path in ["Contents/../secret", "Contents//bad", "Contents/Info.PLIST", "/tmp/file"] {
            XCTAssertFalse(try manifest(extra: [["path": path, "kind": "file", "sha256": String(repeating: "a", count: 64), "size": 1, "mode": 420]]).isValid)
        }
    }
    func testSameContentHashRequiresSameLength() throws {
        let hash = String(repeating: "a", count: 64)
        XCTAssertTrue(try manifest(extra: [["path": "Contents/Resources/duplicate", "kind": "file",
            "sha256": hash, "size": 12, "mode": 420]]).isValid)
        XCTAssertFalse(try manifest(extra: [["path": "Contents/Resources/duplicate", "kind": "file",
            "sha256": hash, "size": 13, "mode": 420]]).isValid)
    }
    func testRejectLinkCycle() throws {
        XCTAssertFalse(try manifest(extra: [
            ["path": "Contents/a", "kind": "symlink", "target": "b"],
            ["path": "Contents/b", "kind": "symlink", "target": "a"]
        ]).isValid)
    }
    func testRejectEscapingLinkAndFileParent() throws {
        XCTAssertFalse(try manifest(extra: [["path": "Contents/link", "kind": "symlink", "target": "../outside"]]).isValid)
        XCTAssertFalse(try manifest(extra: [["path": "Contents/Info.plist/child", "kind": "file", "sha256": String(repeating: "a", count: 64), "size": 1, "mode": 420]]).isValid)
    }
    func testIncrementalDownloadSizeCountsUniqueContent() throws {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "b", count: 64)
        let m = try manifest(extra: [
            ["path": "Contents/Resources/one", "kind": "file", "sha256": b, "size": 20, "mode": 420],
            ["path": "Contents/Resources/two", "kind": "file", "sha256": b, "size": 20, "mode": 420]
        ])
        XCTAssertEqual(m.requiredDownloadBytes(reusableHashes: []), 32)
        XCTAssertEqual(m.requiredDownloadBytes(reusableHashes: [a]), 20)
        XCTAssertEqual(m.requiredDownloadBytes(reusableHashes: [a, b]), 0)
        XCTAssertEqual(m.missingBlobs(reusableHashes: []).map(\.hash), [a, b])
        XCTAssertEqual(m.missingBlobs(reusableHashes: [a]).map(\.size), [20])
        XCTAssertTrue(m.missingBlobs(reusableHashes: [a, b]).isEmpty)
    }

}
