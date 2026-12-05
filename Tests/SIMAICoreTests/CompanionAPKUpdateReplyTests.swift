import Foundation
import XCTest
@testable import SIMAICore

final class CompanionAPKUpdateReplyTests: XCTestCase {
    func testBothResponseEnvelopes() {
        XCTAssertEqual(CompanionAPKUpdateReply.code(from: Data(#"{"error":"CALL_ACTIVE"}"#.utf8)), "CALL_ACTIVE")
        XCTAssertEqual(CompanionAPKUpdateReply.code(from: Data(#"{"ok":false,"result":"SIGNATURE_MISMATCH"}"#.utf8)), "SIGNATURE_MISMATCH")
        XCTAssertEqual(CompanionAPKUpdateReply.code(from: Data(#"{"error":"forbidden","result":"INSTALLED"}"#.utf8)), "forbidden")
        XCTAssertEqual(CompanionAPKUpdateReply.code(from: Data("not json".utf8)), "")
    }

    func testOnlyDefiniteFailuresSkipVersionReconciliation() {
        for code in ["CALL_ACTIVE", "CALL_OR_TRUST_CHANGED", "SIGNATURE_MISMATCH", "INSTALL_BUSY", "STAGE_OR_HASH_FAILED", "SECURE_KEYGUARD", "SCREEN_PREPARATION_FAILED"] {
            XCTAssertTrue(CompanionAPKUpdateReply.isDefiniteRejection(code))
        }
        for code in ["", "INSTALL_VERIFY_FAILED", "INSTALL_SENT_VERIFY_PENDING", "SHELL_OPERATION_FAILED", "UPLOAD_OR_INSTALL_EXCEPTION"] {
            XCTAssertFalse(CompanionAPKUpdateReply.isDefiniteRejection(code))
        }
    }
}
