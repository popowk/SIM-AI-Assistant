import Foundation

public enum CallQualityDiagnostics {
    public static func milliseconds(from start: TimeInterval?, to end: TimeInterval) -> Int? {
        guard let start, start.isFinite, end.isFinite, start >= 0, end >= start,
              end - start <= 86_400 else { return nil }
        return Int(((end - start) * 1000).rounded())
    }

    // Explicit allowlist of bounded counters and monotonic offsets.
    // Never export arbitrary recording metadata or strings.
    public static func numericFields(_ metadata: [String: Any]) -> [String: String] {
        let keys = ["callerFrames", "assistantFrames", "callerDurationMs", "assistantDurationMs",
            "authorizedOffsetMs", "callerFirstFrameOffsetMs", "assistantFirstFrameOffsetMs",
            "callerLastFrameOffsetMs", "assistantLastFrameOffsetMs", "streamEndOffsetMs",
            "estimatedConnectToCallerFirstFrameMs", "estimatedConnectToAssistantFirstFrameMs",
            "observedOffhookToCallerFirstFrameMs", "callerLastFrameToStreamEndMs",
            "assistantLastFrameToStreamEndMs", "bufferLimitRejectedFrames", "downlinkProtocolVersion",
            "downlinkSequenceMissingFrames", "downlinkMaxPhoneReadIntervalMs", "uplinkSocketWriteFailures",
            "uplinkAckSegments", "uplinkAckUnavailableSegments", "uplinkAckComparableSentFrames",
            "uplinkAckAcceptedFrames", "uplinkAckUnconfirmedFrames", "transportRecoveryCount",
            "transportRecoveryGapMs", "callerArrivalGapCount", "callerMaxArrivalGapMs",
            "assistantArrivalGapCount", "assistantMaxArrivalGapMs"]
        var result: [String: String] = [:]
        for key in keys {
            if let number = metadata[key] as? Int, (0...86_400_000).contains(number) {
                result[key] = String(number)
            }
        }
        return result
    }

    /// Compare state event timestamps from the same phone/session only.
    /// This is not hardware audio timing and must not be called missing audio.
    public static func phoneConnectedDurationMs(originalSession: String, originalSequence: Int,
                                                 snapshot: PhoneBridgeSnapshot) -> Int? {
        guard snapshot.schema == 1, snapshot.running, !originalSession.isEmpty,
              snapshot.session == originalSession, originalSequence > 0,
              originalSequence < Int.max, snapshot.seq > originalSequence,
              let connected = snapshot.events.first(where: { $0.seq == originalSequence && $0.state == "OFFHOOK" }),
              let ended = snapshot.events.first(where: { $0.seq == originalSequence + 1 && $0.state == "IDLE" }),
              connected.at > 0, ended.at >= connected.at,
              ended.at - connected.at <= 86_400_000 else { return nil }
        return Int(ended.at - connected.at)
    }

    public enum CloseResolution: String {
        case pending = "AUDIO_END_PENDING"
        case normalEnd = "AUDIO_END_PHONE_IDLE_CONFIRMED"
        case stillConnected = "AUDIO_END_PHONE_STILL_CONNECTED"
        case unknown = "AUDIO_END_UNVERIFIED"
    }
    public static func closeResolution(originalSession: String, originalSequence: Int,
                                       snapshot: PhoneBridgeSnapshot, elapsed: TimeInterval) -> CloseResolution {
        // A different monitor session can never confirm the old call, even if
        // its sequence and state happen to match.
        if originalSession.isEmpty || snapshot.session != originalSession { return .unknown }
        guard snapshot.running, originalSequence > 0,
              originalSequence < Int.max, snapshot.seq >= originalSequence,
              elapsed.isFinite, elapsed >= 0 else { return .unknown }
        if snapshot.events.contains(where: { $0.seq == originalSequence + 1 && $0.state == "IDLE" }) ||
            (snapshot.seq == originalSequence + 1 && snapshot.state == "IDLE") {
            return .normalEnd
        }
        guard snapshot.seq == originalSequence, snapshot.state == "OFFHOOK" else { return .unknown }
        return elapsed >= 3 ? .stillConnected : .pending
    }
}

/// Require a stable, fresh mismatch over multiple polls. This affects
/// diagnostics only, never the call state machine or the answer decision.
public struct CallStateMismatchTracker {
    private var key: String?
    private var since: TimeInterval = 0
    private var observations = 0
    private var reported = false
    public init() {}
    public mutating func observe(session: String, sequence: Int, cached: String,
                                 actual: String?, fresh: Bool, now: TimeInterval) -> Bool {
        let states = ["IDLE", "RINGING", "OFFHOOK"]
        guard fresh, let actual, states.contains(actual), states.contains(cached),
              actual != cached, now.isFinite, now >= 0 else {
            key = nil; observations = 0; reported = false
            return false
        }
        let identity = "\(session)|\(sequence)|\(cached)|\(actual)"
        if key != identity || now < since {
            key = identity; since = now; observations = 1; reported = false
            return false
        }
        observations += 1
        if !reported && observations >= 2 && now - since >= 2 {
            reported = true
            return true
        }
        return false
    }
}
