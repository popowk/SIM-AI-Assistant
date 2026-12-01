import Foundation

public enum CallAudioReconnectPolicy {
    public static let maxAttempts = 2

    /// Initial GPT and local sessions have the same ownership rule. A local
    /// takeover is eligible only after its engine has actually become ready.
    public static func mayResumeLocal(ownedCall: Bool, localEngineReady: Bool) -> Bool {
        ownedCall && localEngineReady
    }

    /// A user-muted, unverified or already suspended GPT route must not
    /// start a new recovery attempt or forward previously queued speech.
    public static func mayResumeGPT(configured: Bool, localEngineActive: Bool,
                                    forwarding: Bool, recovering: Bool) -> Bool {
        configured && !localEngineActive && forwarding && !recovering
    }
    public static func mayRetry(ownedCall: Bool, identityGuarded: Bool, sequenced: Bool,
        reason: String, stopped: Bool, attempts: Int, elapsed: TimeInterval) -> Bool {
        ownedCall && identityGuarded && sequenced && !stopped &&
            reason == "AUDIO_REMOTE_CLOSED" && attempts >= 0 && attempts < maxAttempts &&
            elapsed.isFinite && elapsed >= 0 && elapsed < Double(CallAudioSessionPolicy.maxSeconds) - 20
    }
}
