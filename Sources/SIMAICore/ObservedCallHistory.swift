import Foundation

/// Local observations only. No caller ID is inferred from anonymous past events.
public struct ObservedCall: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, CaseIterable, Sendable {
        case answered, unanswered, uncertain
    }
    public let id: String
    public let began: Date
    public var number: String?
    public var connected: Date?
    public var ended: Date?
    public var outcome: Outcome
    public var note: String = ""
    public var simSlot: Int? = nil
    public var seconds: Int? {
        guard let connected, let ended, ended >= connected, outcome == .answered else { return nil }
        return Int(min(86_400, ended.timeIntervalSince(connected)))
    }
}

public struct ObservedCallTracker {
    private var session = ""
    private var sequence = 0
    private var pending: ObservedCall?
    public init() {}

    public mutating func reset() { self = Self() }

    public mutating func observe(_ snapshot: PhoneBridgeSnapshot, events: [PhoneBridgeEvent], now: Date) -> [ObservedCall] {
        guard snapshot.schema == 1, snapshot.running, snapshot.seq > 0,
              !snapshot.session.isEmpty, snapshot.session.count <= 128,
              ["IDLE", "RINGING", "OFFHOOK"].contains(snapshot.state) else { return [] }
        let newSession = snapshot.session != session
        guard newSession || snapshot.seq >= sequence else { return [] }
        var completed: [ObservedCall] = []
        if newSession {
            if var old = pending {
                old.outcome = .uncertain
                completed.append(old)
            }
            pending = nil
            session = snapshot.session
            sequence = 0
        }
        // The history tracker can reset while the bridge cursor is active.
        // Establish an independent baseline; do not import pre-enable events.
        var transitions = (newSession ? [] : events).filter { $0.seq > sequence && $0.seq <= snapshot.seq && $0.isKnownState }
            .sorted { $0.seq < $1.seq }
        if snapshot.seq > sequence && transitions.last?.seq != snapshot.seq {
            let at = snapshot.events.last(where: { $0.seq == snapshot.seq && $0.state == snapshot.state })?.at ??
                Int64(now.timeIntervalSince1970 * 1000)
            if ["IDLE", "OFFHOOK", "RINGING"].contains(snapshot.state) {
                transitions.append(PhoneBridgeEvent(seq: snapshot.seq, state: snapshot.state, at: at))
            }
        }
        for e in transitions where e.seq > sequence {
            let candidate = Date(timeIntervalSince1970: Double(e.at) / 1000)
            let at = abs(candidate.timeIntervalSince(now)) <= 86_400 ? candidate : now
            if sequence > 0 && e.seq != sequence + 1 {
                if var old = pending {
                    old.outcome = .uncertain
                    completed.append(old)
                }
                pending = nil
            }
            sequence = e.seq
            let number = e.seq == snapshot.seq && ["RINGING", "OFFHOOK"].contains(snapshot.state) ?
                CallRecordNumber.validated(snapshot.callerNumber) : nil
            let slot = e.seq == snapshot.seq ? snapshot.confirmedSIMSlot : nil
            switch e.state {
            case "RINGING":
                if var old = pending {
                    old.outcome = .uncertain
                    completed.append(old)
                }
                pending = ObservedCall(id: session + ":" + String(e.seq), began: at,
                    number: number, connected: nil, ended: nil, outcome: .uncertain, simSlot: slot)
            case "OFFHOOK":
                if let old = pending, let oldSlot = old.simSlot, let slot, oldSlot != slot {
                    completed.append(old)
                    pending = nil
                }
                if pending != nil, pending?.connected == nil {
                    pending?.connected = at
                    if pending?.number == nil { pending?.number = number }
                }
            case "IDLE":
                if var old = pending {
                    if at >= old.began && (old.connected == nil || at >= old.connected!) {
                        old.ended = at
                        old.outcome = old.connected == nil ? .unanswered : .answered
                    }
                    completed.append(old)
                }
                pending = nil
            default: break
            }
        }
        if snapshot.seq == sequence, snapshot.state == "RINGING", pending?.id == session + ":" + String(sequence), pending?.simSlot == nil {
            pending?.simSlot = snapshot.confirmedSIMSlot
        }
        if snapshot.seq == sequence && ["RINGING", "OFFHOOK"].contains(snapshot.state),
           pending?.number == nil, let number = CallRecordNumber.validated(snapshot.callerNumber) {
            pending?.number = number
        }
        return completed
    }
}
