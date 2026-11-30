import Foundation
import XCTest
@testable import SIMAICore

final class FeishuWiFiConfigurationTests: XCTestCase {
    func testWireBodyPreservesDisableAndExactSecret() throws {
        let config = FeishuWiFiConfiguration(webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/example-only",
                                            secret: "test\\\"中文", enabled: false)
        let data = try XCTUnwrap(config.encoded())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["webhook", "secret", "enabled"]))
        XCTAssertEqual(json["secret"] as? String, config.secret)
        XCTAssertEqual(json["enabled"] as? Bool, false)
        XCTAssertNil(FeishuWiFiConfiguration(webhook: config.webhook,
            secret: String(repeating: "中", count: 100), enabled: true).encoded())
    }

    func testAcknowledgmentRequiresAllFieldsAndMatchingEnable() {
        let valid = Data(#"{"ok":true,"configured":true,"enabled":false,"smsPermissionGranted":false}"#.utf8)
        XCTAssertEqual(FeishuWiFiSyncOutcome.parse(status: 200, body: valid, expectedEnabled: false),
                       .saved(smsPermissionGranted: false))
        XCTAssertEqual(FeishuWiFiSyncOutcome.parse(status: 200, body: valid, expectedEnabled: true), .invalidResponse)
        XCTAssertEqual(FeishuWiFiSyncOutcome.parse(status: 200, body: Data(#"{"ok":true}"#.utf8), expectedEnabled: false), .invalidResponse)
        XCTAssertEqual(FeishuWiFiSyncOutcome.parse(status: 403, body: valid, expectedEnabled: false), .unauthorized)
        XCTAssertEqual(FeishuWiFiSyncOutcome.parse(status: 404, body: valid, expectedEnabled: false), .unsupported)
    }
}
