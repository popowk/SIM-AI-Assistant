import XCTest
@testable import SIMAICore

final class OutgoingSMSTests: XCTestCase {
    func testValidAndInvalidManualSMS() {
        XCTAssertEqual(OutgoingSMS(number: " +8613800000000 ", message: "你好")?.number, "+8613800000000")
        for number in ["", "12", "123;456", "123,456", "+123abc"] {
            XCTAssertNil(OutgoingSMS(number: number, message: "hello"))
        }
        XCTAssertNil(OutgoingSMS(number: "12345", message: " \n "))
        XCTAssertNil(OutgoingSMS(number: "12345", message: String(repeating: "字", count: 501)))
    }
}
