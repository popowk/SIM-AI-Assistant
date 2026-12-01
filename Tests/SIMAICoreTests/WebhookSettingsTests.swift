import Foundation
import XCTest
@testable import SIMAICore

final class WebhookSettingsTests: XCTestCase {
    func testLegacyKeychainJSONDecodesWithProviderNeutralType() throws {
        let legacyJSON = Data(#"{"webhook":"https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234","signingSecret":"","enabled":true}"#.utf8)
        let settings = try JSONDecoder().decode(WebhookSettings.self, from: legacyJSON)
        XCTAssertEqual(settings.provider, .wecom)
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.signingSecret, "")
        XCTAssertTrue(WebhookSettings.validWebhook(settings.webhook))
    }

    func testEncodingKeepsExistingKeychainFieldNames() throws {
        let settings = WebhookSettings(
            webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/example-1234",
            signingSecret: "legacy-secret", enabled: false)
        let data = try JSONEncoder().encode(settings)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["webhook", "signingSecret", "enabled"]))
        XCTAssertEqual(json["signingSecret"] as? String, "legacy-secret")
        XCTAssertEqual(json["enabled"] as? Bool, false)
    }

    func testLegacyTypeAliasUsesTheSameModel() throws {
        let settings = FeishuWebhookSettings(
            webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/example-1234",
            signingSecret: "secret", enabled: true)
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(WebhookSettings.self, from: encoded), settings)
    }

    func testInvalidProviderDoesNotBecomeValidDuringDecode() throws {
        let data = Data(#"{"webhook":"https://example.invalid/hook","signingSecret":"","enabled":true}"#.utf8)
        let settings = try JSONDecoder().decode(WebhookSettings.self, from: data)
        XCTAssertNil(settings.provider)
        XCTAssertFalse(WebhookSettings.validWebhook(settings.webhook))
    }
}
