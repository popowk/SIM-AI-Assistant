import XCTest
@testable import SIMAICore

final class LocalSpeechPhrasesTests: XCTestCase {
    func testLegacyOpeningAndGoodbyeKeepExistingApprovalText() {
        let custom = ["greeting": "喂，你好，有什么事情吗？", "goodbye": "好的，再见。"]
        let previousReview = LocalReceptionPolicy.Reply.allCases.map {
            custom[$0.rawValue] ?? $0.text
        }.joined(separator: "\n")
        XCTAssertEqual(LocalSpeechPhrases.review(custom), previousReview)
        XCTAssertEqual(LocalSpeechPhrases.review(LocalSpeechPhrases.effective(custom)), previousReview)
    }

    func testAllEightEditableRepliesUseSameTextForReviewAndPlayback() throws {
        var draft: [String: String] = [:]
        for reply in LocalSpeechPhrases.editable { draft[reply.rawValue] = "自定义" + reply.rawValue }
        let saved = try XCTUnwrap(LocalSpeechPhrases.validated(draft))
        XCTAssertEqual(saved.count, 8)
        let effective = LocalSpeechPhrases.effective(saved)
        for reply in LocalSpeechPhrases.editable {
            XCTAssertEqual(effective[reply.rawValue], draft[reply.rawValue])
            XCTAssertEqual(LocalSpeechPhrases.text(for: reply, custom: saved[reply.rawValue]), draft[reply.rawValue])
        }
        XCTAssertEqual(LocalSpeechPhrases.review(saved), LocalReceptionPolicy.Reply.allCases.map {
            effective[$0.rawValue] ?? ""
        }.joined(separator: "\n"))
    }

    func testBlankDefaultsAndValidation() {
        XCTAssertEqual(LocalSpeechPhrases.validated(["greeting": "  "])?["greeting"], LocalReceptionPolicy.Reply.greeting.text)
        XCTAssertNil(LocalSpeechPhrases.validated(["greeting": String(repeating: "字", count: 101)]))
        XCTAssertNotNil(LocalSpeechPhrases.validated(["greeting": String(repeating: "字", count: 100)]))
        XCTAssertNil(LocalSpeechPhrases.validated(["purpose": "第一行\n第二行"]))
    }

    func testSensitiveWarningCannotBeOverridden() throws {
        let draft = ["noSensitive": "custom", "greeting": "您好"]
        XCTAssertFalse(LocalSpeechPhrases.editable.contains(.noSensitive))
        XCTAssertNil(try XCTUnwrap(LocalSpeechPhrases.validated(draft))["noSensitive"])
        XCTAssertEqual(LocalSpeechPhrases.effective(draft)["noSensitive"], LocalReceptionPolicy.Reply.noSensitive.text)
        XCTAssertEqual(LocalSpeechPhrases.text(for: .noSensitive, custom: "custom"), LocalReceptionPolicy.Reply.noSensitive.text)
    }
}
