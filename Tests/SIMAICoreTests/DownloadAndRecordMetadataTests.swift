import Foundation
import XCTest
@testable import SIMAICore

final class DownloadAndRecordMetadataTests: XCTestCase {
    func testFixedMirrorRoutesAndOfficialFallback() {
        XCTAssertEqual(DownloadSource.domestic.assetBases().map(\.host), ["git.wksite.cn", "github.com"])
        XCTAssertEqual(DownloadSource.official.assetBases().map(\.host), ["github.com"])
        XCTAssertEqual(DownloadSource.domestic.modelHosts, ["hf-mirror.com", "huggingface.co"])
        XCTAssertEqual(DownloadSource.official.modelHosts, ["huggingface.co"])
        XCTAssertEqual(DownloadSource.domestic.releasePage().absoluteString,
                       "https://git.wksite.cn/popowk/SIM-AI-Assistant/releases/tag/stable-latest")
        XCTAssertTrue(DownloadSource.domestic.modelBases(revision: "abcdef").allSatisfy {
            $0.scheme == "https" && $0.path.hasSuffix("/resolve/abcdef")
        })
    }
    func testRecordNumberValidation() {
        XCTAssertEqual(CallRecordNumber.validated(" +86 13800138000 "), "+86 13800138000")
        XCTAssertNil(CallRecordNumber.validated(nil))
        XCTAssertNil(CallRecordNumber.validated("unknown"))
        XCTAssertNil(CallRecordNumber.validated("+++"))
        XCTAssertNil(CallRecordNumber.validated("123\n456"))
        XCTAssertNil(CallRecordNumber.validated(String(repeating: "1", count: 41)))
    }
}
