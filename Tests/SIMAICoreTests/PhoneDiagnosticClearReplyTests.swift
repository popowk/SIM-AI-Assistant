import Foundation
import XCTest
@testable import SIMAICore

final class PhoneDiagnosticClearReplyTests: XCTestCase {
    func testOnlyExplicitSuccessConfirmsClear() {
        XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 200, data: Data(#"{"cleared":true}"#.utf8)), "CLEARED")
        for data in ["{}", #"{"cleared":false}"#, "invalid"] {
            XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 200, data: Data(data.utf8)), "WIFI_CLEAR_NOT_CONFIRMED")
        }
        XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 403, data: Data()), "WIFI_AUTH_REJECTED")
        XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 409, data: Data()), "PHONE_BUSY_OR_UNCONFIRMED")
        XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 404, data: Data()), "WIFI_OLD_APK")
        XCTAssertEqual(PhoneDiagnosticClearReply.result(status: 503, data: Data()), "WIFI_CLEAR_NOT_CONFIRMED")
    }
}
