import XCTest
@testable import SIMAICore

final class SIMReceptionSettingsTests: XCTestCase {
    func testIndependentSwitchesAndRulesNeverOverrideGlobal() throws {
        var settings = SIMReceptionSettings()
        XCTAssertTrue(settings.enabled(slot: 0))
        XCTAssertTrue(settings.update(slot: 1, enabled: false))
        XCTAssertFalse(settings.enabled(slot: 1))
        XCTAssertTrue(settings.enabled(slot: 0))
        XCTAssertFalse(settings.update(slot: 2, enabled: true))
        var global = ReceptionRules()
        global.blacklist = ["12345"]
        var local = ReceptionRules()
        local.whitelistOnly = true
        local.whitelist = ["12345"]
        XCTAssertTrue(settings.update(slot: 0, rules: local))
        XCTAssertEqual(settings.decision(global: global, slot: 0, number: "12345", at: Date()), .blacklisted)
        XCTAssertEqual(settings.decision(global: ReceptionRules(), slot: 0, number: "54321", at: Date()), .notWhitelisted)
        XCTAssertEqual(SIMReceptionSettings.load(try JSONEncoder().encode(settings)), settings)
        XCTAssertFalse(SIMReceptionSettings.load(Data("broken".utf8)).enabled(slot: 0))
    }
    func testApprovedSpeechIsIndependentAndRestoresInheritedPhrases() throws {
        var settings = SIMReceptionSettings()
        let inherited = LocalSpeechPhrases.effective(["greeting": "共用开场"])
        var draft = inherited
        draft["greeting"] = "二号卡接待"
        draft["noSensitive"] = "不允许修改的内容"
        XCTAssertTrue(settings.saveSpeech(slot: 1, draft: draft))
        XCTAssertEqual(settings.phrases(slot: 1, inherited: inherited)["greeting"], "二号卡接待")
        XCTAssertEqual(settings.phrases(slot: 0, inherited: inherited)["greeting"], "共用开场")
        XCTAssertEqual(settings.phrases(slot: 1, inherited: inherited)["noSensitive"], LocalReceptionPolicy.Reply.noSensitive.text)
        XCTAssertEqual(SIMReceptionSettings.load(try JSONEncoder().encode(settings)), settings)
        draft["greeting"] = String(repeating: "字", count: 101)
        XCTAssertFalse(settings.saveSpeech(slot: 1, draft: draft))
        XCTAssertTrue(settings.saveSpeech(slot: 1, draft: nil))
        XCTAssertEqual(settings.phrases(slot: 1, inherited: inherited), inherited)
    }

    func testConfirmedSlotRequiresUniqueMatchingSubscription() {
        let one = PhoneSIMCard(subscriptionId: 7, slot: 0, state: "IDLE")
        let two = PhoneSIMCard(subscriptionId: 8, slot: 1, state: "RINGING")
        XCTAssertEqual(PhoneSIMCard.confirmedSlot(cards: [one,two], trackedSubscription: 8, state: "RINGING"), 1)
        XCTAssertNil(PhoneSIMCard.confirmedSlot(cards: [one,two], trackedSubscription: 7, state: "RINGING"))
        XCTAssertNil(PhoneSIMCard.confirmedSlot(cards: [one,two], trackedSubscription: nil, state: "RINGING"))
        XCTAssertNil(PhoneSIMCard.confirmedSlot(cards: [.init(subscriptionId: 7, slot: 0, state: "OFFHOOK"),two], trackedSubscription: 8, state: "RINGING"))
    }
}
