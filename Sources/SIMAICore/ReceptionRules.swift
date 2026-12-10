import Foundation

/// Rules restrict AI automatic pickup, never reject a call or grant permission.
public struct ReceptionRules: Codable, Equatable, Sendable {
    public var blacklist: [String] = []
    public var whitelist: [String] = []
    public var whitelistOnly = false
    public var scheduleEnabled = false
    public var weekdays: Set<Int> = Set(1...7) // Calendar weekday: Sunday = 1
    public var startMinute = 9 * 60
    public var endMinute = 18 * 60
    public init() {}

    public enum Decision: Equatable {
        case allow, blacklisted, notWhitelisted, numberUnavailable, outsideSchedule
        public var permitted: Bool { self == .allow }
    }

    public static func normalized(_ value: String?) -> String? {
        guard let value = CallRecordNumber.validated(value) else { return nil }
        let result = value.filter { !" ()-.".contains($0) }
        guard result.range(of: #"^\+?[0-9]{1,30}$"#, options: .regularExpression) != nil else { return nil }
        return result
    }
    public static func parse(_ text: String) -> [String]? {
        let lines = text.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == "，" })
        var numbers: [String] = []
        for line in lines {
            let value = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { continue }
            guard let number = normalized(value) else { return nil }
            if !numbers.contains(number) { numbers.append(number) }
            guard numbers.count <= 500 else { return nil }
        }
        return numbers
    }
    public var isValid: Bool {
        (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) &&
        weekdays.isSubset(of: Set(1...7)) && blacklist.count <= 500 && whitelist.count <= 500 &&
        (blacklist + whitelist).allSatisfy { Self.normalized($0) == $0 }
    }
    public func decision(number: String?, at date: Date, calendar: Calendar = .current) -> Decision {
        guard isValid else { return .outsideSchedule }
        if let number = Self.normalized(number) {
            if blacklist.contains(number) { return .blacklisted }
            if whitelistOnly && !whitelist.contains(number) { return .notWhitelisted }
        } else if !blacklist.isEmpty || whitelistOnly { return .numberUnavailable }
        guard scheduleEnabled else { return .allow }
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let day = c.weekday, let hour = c.hour, let minute = c.minute else { return .outsideSchedule }
        let t = hour * 60 + minute
        if startMinute == endMinute { return weekdays.contains(day) ? .allow : .outsideSchedule }
        if startMinute < endMinute {
            return weekdays.contains(day) && t >= startMinute && t < endMinute ? .allow : .outsideSchedule
        }
        let prior = day == 1 ? 7 : day - 1
        return ((weekdays.contains(day) && t >= startMinute) ||
                (weekdays.contains(prior) && t < endMinute)) ? .allow : .outsideSchedule
    }
}
