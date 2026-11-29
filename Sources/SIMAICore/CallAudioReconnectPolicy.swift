import Foundation

public enum CallAudioReconnectPolicy {
    public static let maxAttempts = 2
    public static func mayRetry(ownedLocalCall: Bool, wireless: Bool, sequenced: Bool,
        reason: String, stopped: Bool, attempts: Int, elapsed: TimeInterval) -> Bool {
        ownedLocalCall && wireless && sequenced && !stopped &&
            reason == "AUDIO_REMOTE_CLOSED" && attempts >= 0 && attempts < maxAttempts &&
            elapsed.isFinite && elapsed >= 0 && elapsed < Double(CallAudioSessionPolicy.maxSeconds) - 20
    }
}
