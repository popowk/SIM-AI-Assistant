import Foundation

/// A ring must remain the same and continuously ready before GPT answers.
/// Repeated polls or callbacks never bypass the settling interval.
public struct GPTAnswerDelay {
    public static let settlingSeconds: TimeInterval = 3
    private var session = ""
    private var sequence = 0
    private var readySince: TimeInterval?

    public init() {}

    public mutating func reset() {
        session = ""
        sequence = 0
        readySince = nil
    }

    public mutating func canAnswer(session: String, sequence: Int, ready: Bool,
                                   now: TimeInterval) -> Bool {
        guard ready, !session.isEmpty, sequence > 0, now.isFinite else {
            reset()
            return false
        }
        if self.session != session || self.sequence != sequence ||
            readySince == nil || now < (readySince ?? now) {
            self.session = session
            self.sequence = sequence
            readySince = now
            return false
        }
        return now - (readySince ?? now) >= Self.settlingSeconds
    }
}

/// GPT responds asynchronously. A quiet caller is normal while GPT is
/// preparing its reply. Only a confirmed audible forwarded reply on the
/// current route permits timing; interruption resets the entire window.
/// This is a PCM heuristic, not proof that either party heard the audio.
public struct GPTCallerSilenceTracker {
    public static let minimumSeconds = 15

    /// The simplified GPT toggle keeps the existing shared preference.
    /// Explicitly enabling a disabled setting uses a 3-second local fallback.
    public static func enabledSetting(_ enabled: Bool, existing: Int) -> Int {
        guard enabled else { return 0 }
        let normalized = SilenceHangupPolicy.normalized(existing)
        return normalized == 0 ? 3 : normalized
    }
    private let seconds: Int
    private var quietSince: TimeInterval?
    private var quietFrames = 0
    private var fired = false

    public init(seconds: Int) {
        self.seconds = SilenceHangupPolicy.normalized(seconds) == 0 ? 0 : Self.minimumSeconds
    }

    public var limitReached: Bool { fired }

    public mutating func reset() {
        quietSince = nil
        quietFrames = 0
        fired = false
    }

    public mutating func observe(rms: Double, routeReady: Bool, replySent: Bool,
                                 assistantSpeaking: Bool, now: TimeInterval) -> Bool {
        guard seconds > 0, routeReady, replySent, !assistantSpeaking,
              rms.isFinite, rms >= 0, rms < 0.004, now.isFinite else {
            reset()
            return false
        }
        if let since = quietSince, now < since { reset() }
        if quietSince == nil { quietSince = now }
        guard !fired else { return false }
        quietFrames = min(quietFrames + 1, seconds * 50)
        guard quietFrames >= seconds * 50, now - (quietSince ?? now) >= Double(seconds) else {
            return false
        }
        fired = true
        return true
    }
}
