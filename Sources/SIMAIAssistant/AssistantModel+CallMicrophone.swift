#if os(macOS)
import Foundation
import AVFoundation
import SIMAICore

/// Manual telephone microphone permission and routing.
@MainActor
extension AssistantModel {
    /// Permission callbacks authorize one particular stream and phone event.
    /// A later stop, route switch, or new call must not inherit that request.
    func setLiveVoiceMicrophone(_ enabled: Bool) {
        pendingMicrophonePermission = nil
        if !enabled {
            try? voiceStream?.setMicrophone(false)
            liveVoiceMicrophoneEnabled = false
            if liveVoiceActive && !voiceStreamStopping {
                liveVoiceStatus = "电话下行实时播放中 · Mac 麦克风已静音"
                log(.info, .audio, "用户关闭 Mac 电话上行麦克风")
            }
            return
        }
        guard canEnableLiveVoiceMicrophone,
              let request = CallMicrophonePermissionRequest(audioSession: voiceSessionID,
                  phoneSession: bridgeCursor.session, sequence: bridgeCursor.lastSequence) else { return }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: enableLiveVoiceMicrophone()
        case .notDetermined:
            pendingMicrophonePermission = request
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.pendingMicrophonePermission == request else { return }
                    self.pendingMicrophonePermission = nil
                    guard self.canEnableLiveVoiceMicrophone,
                          request.matches(audioSession: self.voiceSessionID,
                              phoneSession: self.bridgeCursor.session,
                              sequence: self.bridgeCursor.lastSequence) else { return }
                    if granted { self.enableLiveVoiceMicrophone() }
                    else { self.handleMicDenied() }
                }
            }
        default: handleMicDenied()
        }
    }

    private var canEnableLiveVoiceMicrophone: Bool {
        liveVoiceActive && !voiceStreamStopping && !userStoppedReceptionForCall &&
            !gptTransportRecovering && !localFallbackForCurrentRing &&
            !aiReplyToPhoneEnabled && livePhoneState == "OFFHOOK" && voiceStream?.isActive == true
    }

    private func enableLiveVoiceMicrophone() {
        guard canEnableLiveVoiceMicrophone, let voiceStream else { return }
        do {
            try voiceStream.setMicrophone(true)
            liveVoiceMicrophoneEnabled = true
            liveVoiceStatus = "双向实时语音已开启（建议佩戴耳机防止回声）"
            log(.info, .audio, "用户主动开启 Mac 实时通话麦克风")
        } catch {
            liveVoiceMicrophoneEnabled = false
            liveVoiceStatus = "Mac 麦克风启动失败，请检查输入设备及权限"
            let err = error as NSError
            log(.warn, .audio, "实时通话麦克风无法启动",
                details: ["errorDomain": err.domain, "errorCode": "\(err.code)"])
        }
    }
}
#endif
