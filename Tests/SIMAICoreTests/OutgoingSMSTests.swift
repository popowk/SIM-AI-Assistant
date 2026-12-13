import XCTest
@testable import SIMAICore

final class OutgoingSMSTests: XCTestCase {
    func testExplicitSIMRequiresSessionAndValidCard() throws {
        let card = PhoneSIMCard(subscriptionId: 7, slot: 1)
        XCTAssertNil(OutgoingSMS(number: "12345", message: "hello", sim: card))
        let session = UUID().uuidString
        let sms = try XCTUnwrap(OutgoingSMS(number: "12345", message: "hello", sim: card, phoneSession: session))
        XCTAssertEqual(sms.subscriptionId, 7)
        XCTAssertEqual(sms.simSlot, 1)
        XCTAssertEqual(sms.phoneSession, session)
        XCTAssertNil(OutgoingSMS(number: "12345", message: "hello", sim: .init(subscriptionId: -1, slot: 0), phoneSession: session))
    }

    func testSIMInventoryRejectsAmbiguousCallLabels() {
        let one = PhoneSIMCard(subscriptionId: 7, slot: 0, state: "IDLE")
        let two = PhoneSIMCard(subscriptionId: 9, slot: 1, state: "RINGING")
        XCTAssertEqual(PhoneSIMCard.validated([two, one]), [one, two])
        XCTAssertEqual(PhoneSIMCard.activeLabel(cards: [one, two], state: "RINGING"), "SIM 2")
        XCTAssertNil(PhoneSIMCard.activeLabel(cards: [one, two], state: "OFFHOOK"))
        XCTAssertNil(PhoneSIMCard.activeLabel(cards: [.init(subscriptionId: 7, slot: 0, state: "OFFHOOK"), two], state: "RINGING"))
        XCTAssertTrue(PhoneSIMCard.validated([one, one]).isEmpty)
    }

    func testValidAndInvalidManualSMS() {
        XCTAssertEqual(OutgoingSMS(number: " +8613800000000 ", message: "你好")?.number, "+8613800000000")
        for number in ["", "12", "123;456", "123,456", "+123abc"] {
            XCTAssertNil(OutgoingSMS(number: number, message: "hello"))
        }
        XCTAssertNil(OutgoingSMS(number: "12345", message: " \n "))
        XCTAssertNil(OutgoingSMS(number: "12345", message: String(repeating: "字", count: 501)))
    }
}
