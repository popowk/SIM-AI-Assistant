import Foundation

/// Slot-specific restrictions supplement, never override, global restrictions.
/// Settings are scoped to the currently managed single phone in phase one.
public struct SIMReceptionSettings: Codable, Equatable, Sendable {
    private var switches: [Int: Bool] = [:]
    private var perSlot: [Int: ReceptionRules] = [:]
    private var speech: [Int: [String: String]]? = nil
    public init() {}
    public var hasCustomSettings: Bool { !switches.isEmpty || !perSlot.isEmpty || !(speech ?? [:]).isEmpty }
    public func enabled(slot: Int) -> Bool { (0..<2).contains(slot) && (switches[slot] ?? true) }
    public func rules(slot: Int) -> ReceptionRules? { perSlot[slot] }
    public var approvedSpeech: [Int: [String: String]] { speech ?? [:] }
    public func phrases(slot: Int, inherited: [String: String]) -> [String: String] {
        LocalSpeechPhrases.effective(approvedSpeech[slot] ?? inherited)
    }
    public mutating func saveSpeech(slot: Int, draft: [String: String]?) -> Bool {
        guard (0..<2).contains(slot) else { return false }
        if let draft {
            guard let valid = LocalSpeechPhrases.validated(draft) else { return false }
            var updated = approvedSpeech
            updated[slot] = valid
            speech = updated
        } else {
            speech?.removeValue(forKey: slot)
        }
        return true
    }
    public mutating func update(slot: Int, enabled: Bool? = nil, rules: ReceptionRules? = nil) -> Bool {
        guard (0..<2).contains(slot), rules?.isValid != false else { return false }
        if let enabled { switches[slot] = enabled }
        if let rules { perSlot[slot] = rules }
        return true
    }
    public func decision(global: ReceptionRules, slot: Int?, number: String?, at date: Date) -> ReceptionRules.Decision {
        let globalDecision = global.decision(number: number, at: date)
        guard globalDecision.permitted, let slot, let local = perSlot[slot] else { return globalDecision }
        return local.decision(number: number, at: date)
    }
    public static func load(_ data: Data?) -> Self {
        guard let data else { return Self() }
        if let settings = try? JSONDecoder().decode(Self.self, from: data),
           settings.switches.keys.allSatisfy({ (0..<2).contains($0) }),
           settings.perSlot.keys.allSatisfy({ (0..<2).contains($0) }),
           settings.perSlot.values.allSatisfy(\.isValid),
           settings.approvedSpeech.allSatisfy({ (0..<2).contains($0.key) && LocalSpeechPhrases.validated($0.value) == $0.value }) { return settings }
        var blocked = Self()
        blocked.switches = [0: false, 1: false]
        return blocked
    }
}
