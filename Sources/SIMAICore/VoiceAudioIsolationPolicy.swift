import Foundation

/// Only a web view with both live capture and a confirmed per-page output
/// selection may auto-answer in video-safe mode. This ensures that desktop
/// video/audio cannot be silently used as the phone's GPT return path.
public enum VoiceAudioIsolationPolicy {
    public static func canForwardIsolated(
        physicalDefaultOutput: Bool, microphoneCapturing: Bool,
        microphoneVerified: Bool, mediaRouted: Bool
    ) -> Bool {
        physicalDefaultOutput && microphoneCapturing && microphoneVerified && mediaRouted
    }

    public static func browserReady(
        embedded: Bool,
        microphoneCapturing: Bool,
        isolatedMicrophoneVerified: Bool,
        isolationEnabled: Bool,
        isolatedMediaRouted: Bool
    ) -> Bool {
        if !embedded { return true }
        guard microphoneCapturing && isolatedMicrophoneVerified else { return false }
        return !isolationEnabled || isolatedMediaRouted
    }
}

/// Automatic recovery is scoped to the same acknowledged, connected call.
/// A temporary loss of readiness is not a reason to discard a pending resume.
public enum VoiceReturnRecoveryPolicy {
    public static func canResume(
        pending: Bool, automaticAudioRequested: Bool, acknowledged: Bool,
        sameCall: Bool, connected: Bool, active: Bool, stopped: Bool,
        rebuilding: Bool, monitorReady: Bool, routeReady: Bool
    ) -> Bool {
        pending && automaticAudioRequested && acknowledged && sameCall &&
        connected && active && !stopped && !rebuilding && monitorReady && routeReady
    }
}
