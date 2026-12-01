import XCTest
@testable import SIMAICore

final class WebhookProviderTests: XCTestCase {
    func testDetectsOfficialEndpointsOnly() {
        XCTAssertEqual(WebhookProvider.detect("https://open.feishu.cn/open-apis/bot/v2/hook/example-1234"), .feishu)
        XCTAssertEqual(WebhookProvider.detect("https://open.larksuite.com/open-apis/bot/v2/hook/example-1234"), .feishu)
        XCTAssertEqual(WebhookProvider.detect("https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234"), .wecom)
        for invalid in [
            "http://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234",
            "https://qyapi.weixin.qq.com.evil.invalid/cgi-bin/webhook/send?key=example-1234",
            "https://qyapi.weixin.qq.com@evil.invalid/cgi-bin/webhook/send?key=example-1234",
            "https://qyapi.weixin.qq.com:8443/cgi-bin/webhook/send?key=example-1234",
            "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234&key=other-1234",
            "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example-1234#fragment",
            "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=example%2d1234",
            "https://open.feishu.cn/open-apis/bot/v2/hook/example-1234?key=example-1234"
        ] { XCTAssertNil(WebhookProvider.detect(invalid)) }
    }

    func testUTF8LimitIncludesTruncationMarker() {
        let input = String(repeating: "中文🙂", count: 1000)
        let result = WebhookProvider.wecom.boundedText(input)
        XCTAssertLessThanOrEqual(result.utf8.count, 2048)
        XCTAssertTrue(result.hasSuffix("（文字过长，已截断）"))
        XCTAssertEqual(WebhookProvider.wecom.boundedText(String(repeating: "a", count: 2048)).utf8.count, 2048)
        XCTAssertEqual(WebhookProvider.feishu.boundedText(input), input)
    }
}
