import Foundation
import XCTest
@testable import SIMAICore

final class WebhookWiFiConfigurationTests: XCTestCase {
    func testWireBodyPreservesDisableAndExactSecret() throws {
        let config = WebhookWiFiConfiguration(webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/example-only",
                                            secret: "test\\\"中文", enabled: false)
        let data = try XCTUnwrap(config.encoded())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["webhook", "secret", "enabled"]))
        XCTAssertEqual(json["secret"] as? String, config.secret)
        XCTAssertEqual(json["enabled"] as? Bool, false)
        XCTAssertNil(WebhookWiFiConfiguration(webhook: config.webhook,
            secret: String(repeating: "中", count: 100), enabled: true).encoded())
    }

    func testLegacyAliasesPreserveTheSameWireContract() throws {
        let modern = WebhookWiFiConfiguration(webhook: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234", secret: "", enabled: true)
        let legacy = FeishuWiFiConfiguration(webhook: modern.webhook, secret: modern.secret, enabled: modern.enabled)
        let modernJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(modern.encoded())) as? [String: Any])
        let legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(legacy.encoded())) as? [String: Any])
        // JSON object key order is unspecified; compare wire fields, not raw bytes.
        XCTAssertEqual(Set(modernJSON.keys), Set(legacyJSON.keys))
        XCTAssertEqual(modernJSON["webhook"] as? String, legacyJSON["webhook"] as? String)
        XCTAssertEqual(modernJSON["secret"] as? String, legacyJSON["secret"] as? String)
        XCTAssertEqual(modernJSON["enabled"] as? Bool, legacyJSON["enabled"] as? Bool)
        let body = Data(#"{"ok":true,"configured":true,"enabled":true,"smsPermissionGranted":true}"#.utf8)
        let modernResult: WebhookWiFiSyncOutcome = .parse(status: 200, body: body, expectedEnabled: true)
        let legacyResult: FeishuWiFiSyncOutcome = .parse(status: 200, body: body, expectedEnabled: true)
        XCTAssertEqual(modernResult, legacyResult)
    }

    func testAcknowledgmentRequiresAllFieldsAndMatchingEnable() {
        let valid = Data(#"{"ok":true,"configured":true,"enabled":false,"smsPermissionGranted":false}"#.utf8)
        XCTAssertEqual(WebhookWiFiSyncOutcome.parse(status: 200, body: valid, expectedEnabled: false),
                       .saved(smsPermissionGranted: false))
        XCTAssertEqual(WebhookWiFiSyncOutcome.parse(status: 200, body: valid, expectedEnabled: true), .invalidResponse)
        XCTAssertEqual(WebhookWiFiSyncOutcome.parse(status: 200, body: Data(#"{"ok":true}"#.utf8), expectedEnabled: false), .invalidResponse)
        XCTAssertEqual(WebhookWiFiSyncOutcome.parse(status: 403, body: valid, expectedEnabled: false), .unauthorized)
        XCTAssertEqual(WebhookWiFiSyncOutcome.parse(status: 404, body: valid, expectedEnabled: false), .unsupported)
    }
}
