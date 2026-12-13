import Foundation

/// Anonymous phone-state updates from SIM AI Companion over a local USB ADB tunnel.
/// Historical events remain anonymous; authenticated live snapshots may include optional caller ID.
public struct PhoneBridgeEvent: Codable, Equatable {
    public let seq: Int
    public let state: String
    public let at: Int64

    public var isKnownState: Bool {
        ["IDLE", "RINGING", "OFFHOOK"].contains(state)
    }
}

public struct PhoneSIMCard: Codable, Equatable, Sendable, Identifiable {
    public let subscriptionId: Int
    public let slot: Int
    public let state: String?
    public var id: Int { subscriptionId }
    public var isValid: Bool { subscriptionId >= 0 && (0..<8).contains(slot) }
    public var label: String { "SIM \(slot + 1)" }

    public init(subscriptionId: Int, slot: Int, state: String? = nil) {
        self.subscriptionId = subscriptionId
        self.slot = slot
        self.state = state
    }

    public static func validated(_ cards: [Self]?) -> [Self] {
        guard let cards, cards.count <= 8, cards.allSatisfy(\.isValid),
              Set(cards.map(\.subscriptionId)).count == cards.count,
              Set(cards.map(\.slot)).count == cards.count else { return [] }
        return cards.sorted { $0.slot < $1.slot }
    }

    public static func confirmedSlot(cards: [Self], trackedSubscription: Int?, state: String) -> Int? {
        let valid = validated(cards)
        guard !valid.isEmpty, activeLabel(cards: valid, state: state) != nil,
              let card = valid.first(where: { $0.state == state }) else { return nil }
        if let trackedSubscription, trackedSubscription != card.subscriptionId { return nil }
        if valid.count > 1 && trackedSubscription == nil { return nil }
        return card.slot
    }

    /// A display hint only, never authorization to control a call.
    public static func activeLabel(cards: [Self], state: String) -> String? {
        guard state == "RINGING" || state == "OFFHOOK", !cards.isEmpty,
              cards.allSatisfy({ ["IDLE", "RINGING", "OFFHOOK"].contains($0.state ?? "") }) else { return nil }
        let active = cards.filter { $0.state != "IDLE" }
        return active.count == 1 && active.first?.state == state ? active.first?.label : nil
    }
}

public struct PhoneBridgeSnapshot: Codable, Equatable {
    public let schema: Int
    public let session: String
    public let running: Bool
    public let state: String
    public let seq: Int
    public let events: [PhoneBridgeEvent]
    public let updatedAt: Int64?
    public var callerNumber: String? = nil
    /// Only anonymous Android-side diagnostics; old APKs may omit these keys.
    public var answerPermissionGranted: Bool? = nil
    public var privateAnswerPollerActive: Bool? = nil
    public var adbBroadcastAnswerAvailable: Bool? = nil
    /// Current Android TelephonyManager state, as opposed to callback cache.
    public var realPhoneState: String? = nil
    public var realPhoneStateAt: Int64? = nil
    public var lastAnswerTransport: String? = nil
    public var orderedAnswerReplyAvailable: Bool? = nil
    public var privateAnswerSequence: Int? = nil
    public var privateAnswerResult: String? = nil
    public var shizukuReady: Bool? = nil
    public var shizukuAudioReady: Bool? = nil
    public var shizukuAudioStartupStage: String? = nil
    public var wifiListening: Bool? = nil
    public var simCards: [PhoneSIMCard]? = nil
    public var activeSubscriptionId: Int? = nil
    public var simRoutingSupported: Bool? = nil
    public var confirmedSIMSlot: Int? {
        PhoneSIMCard.confirmedSlot(cards: simCards ?? [], trackedSubscription: activeSubscriptionId, state: state)
    }

    /// Private-file transport uses a periodically refreshed timestamp; this
    /// prevents a killed Android service's last snapshot appearing online.
    public func isFresh(referenceMilliseconds now: Int64, maxAgeMilliseconds: Int64 = 90_000,
                        maxFutureSkewMilliseconds: Int64 = 0) -> Bool {
        guard let updatedAt, updatedAt > 0, now > 0 else { return false }
        if updatedAt > now { return updatedAt - now <= maxFutureSkewMilliseconds }
        return now - updatedAt <= maxAgeMilliseconds
    }

    public func newEvents(after lastSequence: Int) -> [PhoneBridgeEvent] {
        guard schema == 1 else { return [] }
        var seen = Set<Int>()
        return events.filter { $0.isKnownState && $0.seq > lastSequence && $0.seq <= seq }
            .sorted { $0.seq < $1.seq }
            .filter { seen.insert($0.seq).inserted }
    }
}


/// Maintains exactly-once delivery across reconnects to the same Android session.
/// The cursor resets ONLY when the Android monitor service starts a genuinely new session.
public struct PhoneBridgeCursor {
    public private(set) var session: String = ""
    public private(set) var lastSequence: Int = 0
    public private(set) var lastUpdatedAt: Int64?
    public private(set) var lastState: String?

    public init() {}

    /// A rejected response must not clear retry failures or refresh the last
    /// successful observation. Both ADB paths and Wi-Fi use this same rule.
    public func accepts(_ snapshot: PhoneBridgeSnapshot) -> Bool {
        snapshot.schema == 1 && snapshot.running && !snapshot.session.isEmpty &&
        snapshot.events.count <= 64 &&
        ["IDLE", "RINGING", "OFFHOOK"].contains(snapshot.state) &&
        BridgeRetryPolicy.acceptsWirelessSequence(session: snapshot.session, sequence: snapshot.seq,
            previousSession: session, previousSequence: lastSequence) &&
        (snapshot.session != session || snapshot.seq != lastSequence ||
            lastState == nil || snapshot.state == lastState)
    }

    /// Re-reading an unchanged private file is not a new phone observation.
    /// Establish a baseline after a monitor restart before trusting advancement.
    public func advancesHeartbeat(_ snapshot: PhoneBridgeSnapshot) -> Bool {
        guard accepts(snapshot), session == snapshot.session,
              let previous = lastUpdatedAt, let next = snapshot.updatedAt,
              previous > 0, next > previous else { return false }
        return true
    }

    public mutating func consume(_ snapshot: PhoneBridgeSnapshot) -> [PhoneBridgeEvent] {
        guard accepts(snapshot) else { return [] }
        if session != snapshot.session {
            // A first connection (or a restarted Android listener) can
            // return up to 64 historic call transitions. Establish a
            // baseline without treating those events as new live calls.
            // The current snapshot.state is still handled separately by Mac.
            session = snapshot.session
            lastSequence = snapshot.seq
            lastState = snapshot.state
            lastUpdatedAt = snapshot.updatedAt
            return []
        }
        if let stamp = snapshot.updatedAt, stamp > (lastUpdatedAt ?? 0) { lastUpdatedAt = stamp }
        let fresh = snapshot.newEvents(after: lastSequence)
        lastSequence = max(lastSequence, snapshot.seq)
        lastState = snapshot.state
        return fresh
    }
}
