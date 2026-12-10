import Foundation
import XCTest
@testable import SIMAICore

final class ReceptionRulesTests: XCTestCase {
    func testListsAndUnknown() {
        var rules = ReceptionRules()
        let now = Date()
        XCTAssertEqual(rules.decision(number: nil, at: now), .allow)
        rules.blacklist = ["+8613800138000"]
        rules.whitelist = ["+8613800138000", "10086"]
        rules.whitelistOnly = true
        XCTAssertEqual(rules.decision(number: "+86 13800138000", at: now), .blacklisted)
        XCTAssertEqual(rules.decision(number: "10086", at: now), .allow)
        XCTAssertEqual(rules.decision(number: "13800138000", at: now), .notWhitelisted)
        XCTAssertEqual(rules.decision(number: nil, at: now), .numberUnavailable)
        XCTAssertEqual(ReceptionRules.parse("10086\n10086, +86 123"), ["10086", "+86123"])
        XCTAssertNil(ReceptionRules.parse("123\ninvalid"))
    }
    func testOvernightScheduleUsesStartingDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7)))
        var rules = ReceptionRules()
        rules.scheduleEnabled = true
        rules.weekdays = [2]
        rules.startMinute = 22 * 60
        rules.endMinute = 6 * 60
        func decision(_ hour: Int) -> ReceptionRules.Decision {
            rules.decision(number: nil, at: monday.addingTimeInterval(Double(hour) * 3600), calendar: calendar)
        }
        XCTAssertEqual(decision(21), .outsideSchedule)
        XCTAssertEqual(decision(22), .allow)
        XCTAssertEqual(decision(29), .allow)
        XCTAssertEqual(decision(30), .outsideSchedule)
    }
}
