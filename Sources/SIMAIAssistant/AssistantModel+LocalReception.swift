#if os(macOS)
import Foundation
import AppKit
import AVFoundation
import SIMAICore

@MainActor
extension AssistantModel {
    // MARK: - Lightweight offline telephone reception
    private func stopLocalReceptionEngine(status: String) {
        // Invalidate late callbacks before releasing the old recognizer.
        localEngineGeneration = UUID()
        localReceptionEngine?.stop()
        localReceptionEngine = nil
        localReceptionReady = false
        localReceptionPreparing = false
        localReceptionStatus = status
    }

    func setGPTCaptureEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        gptCaptureEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_GPT_CAPTURE")
        if enabled && !localReceptionEnabled { prepareLocalReception() }
        else if !enabled && !localReceptionEnabled && !localFallbackEnabled {
            stopLocalReceptionEngine(status: "本地引擎已停止")
        }
    }
    func setLocalFallbackEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        localFallbackEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_LOCAL_FALLBACK")
        if enabled && !localReceptionEnabled { prepareLocalReception() }
        else if !enabled && !localReceptionEnabled && !gptCaptureEnabled {
            stopLocalReceptionEngine(status: "本地备用引擎已停止")
        }
    }

    /// Only before answering the same tracked ring. Never answer a new call
    /// on the strength of an earlier call or an unprepared offline engine.
    @discardableResult
    func tryLocalFallbackBeforeAnswer(reason: String) -> Bool {
        guard localSpeechApproved, localFallbackEnabled, !localReceptionEnabled, !localFallbackForCurrentRing,
              autoCallEnabled, localReceptionReady, localReceptionEngine?.isReady == true,
              phoneAudioTransportReady, livePhoneState == "RINGING", !answerCallBusy,
              !automaticAnswerRequested, !automaticAnswerAcknowledged,
              !liveVoiceActive, !liveVoiceStarting, !adbInstalling,
              bridgeCursor.session == observedRingingSession,
              bridgeCursor.lastSequence == observedRingingSequence,
              !bridgeCursor.session.isEmpty, bridgeCursor.lastSequence > 0,
              useShizukuWiFi || embeddedAudioProbeAvailable else { return false }
        localFallbackForCurrentRing = true
        incomingVoicePending = false; incomingVoiceDeadline = nil
        incomingPreflightPassed = false; incomingPreflightRunning = false
        incomingVoiceBlockedUntilIdle = true; voiceSessionPrepared = false
        autoStartedWebVoiceForRing = false
        embeddedVoiceBrowser.stopVoiceSessionIfActive()
        hideEmbeddedVoiceWindow()
        restoreAutomaticGPTOutput(forceInput: true)
        autoCallState.reset()
        log(.warn, .audio, "GPT 接听前未就绪，切换至已准备的本地接待", details: ["reason": reason])
        reactToLocalReception("RINGING")
        return true
    }
    func setLocalReceptionEnabled(_ enabled: Bool) {
        guard !liveVoiceActive, !liveVoiceStarting, !answerCallBusy,
              livePhoneState != "OFFHOOK", livePhoneState != "RINGING" else {
            alertText = "请在电话空闲时切换语音引擎。"; return
        }
        if localReceptionEnabled == enabled { return }
        localReceptionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_LOCAL_RECEPTION")
        if enabled {
            setEmbeddedVoiceBrowserEnabled(false)
            restoreAutomaticGPTOutput(forceInput: true, userRequested: true)
            prepareLocalReception()
        } else {
            stopLocalReceptionEngine(status: "本地引擎已停止")
            localCallAudioRequested = false
            localRingSession = ""; localRingSequence = 0
            manualLocalRingSession = ""; manualLocalRingSequence = 0
            localAudioAttemptedForRing = false
            setEmbeddedVoiceBrowserEnabled(true)
            if localFallbackEnabled || gptCaptureEnabled { prepareLocalReception() }
        }
    }

    func downloadLocalModel() {
        guard !localModelDownloading, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        localModelDownloading = true
        localModelStatus = LocalModelStore.filesPresent ? "校验模型…" : "下载模型…"
        let source = downloadSource
        Task { [weak self] in
            do {
                // Check and repair on a worker, never block the UI with model hashes.
                try await Task.detached(priority: .utility) {
                    try await LocalModelStore.download(source: source)
                }.value
                guard let self else { return }
                self.localModelDownloading = false
                self.localModelStatus = "模型已下载并校验，升级时保留"
                if self.localReceptionEnabled || self.localFallbackEnabled || self.gptCaptureEnabled { self.prepareLocalReception(force: true) }
            } catch {
                guard let self else { return }
                self.localModelDownloading = false
                self.localModelStatus = "模型下载或校验失败"
                self.alertText = "模型下载或校验失败，请重试。"
            }
        }
    }

    func prepareLocalReception(force: Bool = false) {
        guard localReceptionEnabled || localFallbackEnabled || gptCaptureEnabled else { return }
        guard !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        // Model preparation will resume after the download task finishes.
        guard !localModelDownloading else { return }
        guard LocalModelStore.filesPresent else {
            stopLocalReceptionEngine(status: "请手动下载本地识别模型")
            if localReceptionEnabled { autoCallStatus = "本地模型未下载，暂停自动接待" }
            return
        }
        let phrases = localSpeechPhrases
        let customPhrases = Dictionary(uniqueKeysWithValues: LocalReceptionPolicy.Reply.allCases.map {
            ($0, LocalSpeechPhrases.text(for: $0, custom: phrases[$0.rawValue]))
        })
        // Enabling another consumer of the same engine or approving unchanged
        // phrases should not restart ASR or render all fixed replies again.
        let variants = simReceptionSettings.approvedSpeech.mapValues { values in
            Dictionary(uniqueKeysWithValues: LocalReceptionPolicy.Reply.allCases.map {
                ($0, LocalSpeechPhrases.text(for: $0, custom: values[$0.rawValue]))
            })
        }
        if !force, localReceptionEngine?.canReuse(phrases: customPhrases, variants: variants) == true { return }
        localEngineGeneration = UUID()
        let generation = localEngineGeneration
        localReceptionEngine?.stop()
        localReceptionReady = false
        localReceptionPreparing = true
        localReceptionStatus = "正在加载本地语音引擎…"
        let engine = LocalReceptionEngine(customPhrases: customPhrases, simPhrases: variants) { [weak self] event in
            Task { @MainActor in
                guard let self, self.localEngineGeneration == generation,
                      self.localReceptionEnabled || self.localFallbackEnabled || self.gptCaptureEnabled else { return }
                switch event {
                case .ready:
                    self.localReceptionReady = true
                    self.localReceptionPreparing = false
                    self.localReceptionStatus = "中文识别与系统语音实际预检通过，等待来电"
                    if self.localReceptionEnabled { self.autoCallStatus = self.autoCallEnabled ? "离线接待已就绪" : "离线接待已就绪；自动接听关闭" }
                    self.log(.info, .audio, "本地接待模型与固定语音已准备", details: ["stage": "LOCAL_RECEPTION_READY"])
                case .status(let status):
                    self.localReceptionStatus = status
                case .heard(let text):
                    self.localReceptionText.append(text)
                    self.localReceptionText = Array(self.localReceptionText.suffix(16))
                    self.log(.info, .audio, "本地接待识别到一句来电者语音", details: ["stage": "LOCAL_ASR_ENDPOINT"])
                case .replyTiming(let lastAudible, let endpointToSocket):
                    var fields = ["stage": "LOCAL_REPLY_TIMING", "endpointToSocketMs": String(endpointToSocket)]
                    if let lastAudible { fields["lastAudibleToEndpointMs"] = String(lastAudible) }
                    self.log(.info, .audio, "本地回复首个可听电平帧已写入音频通道", details: fields)
                case .phrasePreparation(let milliseconds):
                    self.log(.info, .audio, "固定话术语音预生成完成",
                             details: ["stage": "LOCAL_TTS_PREPARED", "ttsPreparationMs": String(milliseconds)])
                case .failed(let code):
                    self.localReceptionReady = false
                    self.localReceptionPreparing = false
                    self.localReceptionStatus = code == "LOCAL_CHINESE_VOICE_UNAVAILABLE"
                        ? "未能生成中文系统语音。请在系统设置→辅助功能→朗读内容中安装 Tingting 中文语音，再点准备。"
                        : "本地引擎不可用：" + code
                    if code == "LOCAL_MODEL_MISSING_OR_INVALID" {
                        self.localModelStatus = "模型缺失或校验失败，请手动重新下载"
                    }
                    if self.localReceptionEnabled || self.localFallbackForCurrentRing { self.autoCallStatus = "本地引擎不可用，暂停自动接待" }
                    self.log(.warn, .audio, "本地接待引擎预检或执行失败", details: ["reason": code])
                    if (self.localReceptionEnabled || self.localFallbackForCurrentRing) && (self.liveVoiceActive || self.liveVoiceStarting) { self.stopLiveVoice() }
                }
            }
        }
        localReceptionEngine = engine
        engine.prepare()
    }

    func localReceptionBlock(requireAutoAnswer: Bool) -> String? {
        if requireAutoAnswer && !autoCallEnabled { return "AUTO_DISABLED" }
        // Rule evaluation is only for a new automatic ring, never for
        // an already-connected call or a manual answer.
        if requireAutoAnswer && livePhoneState == "RINGING" && !automaticReceptionAllowed() {
            return "AUTO_DISABLED"
        }
        if !localSpeechApproved { return "SPEECH_REVIEW_REQUIRED" }
        if !localReceptionReady || localReceptionEngine?.isReady != true { return "MODEL_NOT_READY" }
        if adbInstalling { return "PHONE_BUSY" }
        if !phoneAudioTransportReady { return useShizukuWiFi ? "WIFI_AUDIO_NOT_READY" : "USB_AUDIO_NOT_READY" }
        if !useShizukuWiFi && !embeddedAudioProbeAvailable { return "HELPER_MISSING" }
        return nil
    }

    private func reportLocalReceptionBlock(_ reason: String, state: String) {
        let status: String
        switch reason {
        case "AUTO_DISABLED": status = "自动接听已关闭"
        case "SPEECH_REVIEW_REQUIRED": status = "请确认本地接待话术"
        case "MODEL_NOT_READY": status = "本地语音引擎未就绪"
        case "PHONE_BUSY": status = "手机安装或音频测试中，暂停接待"
        case "WIFI_AUDIO_NOT_READY": status = "Shizuku 音频未就绪，暂不能接待"
        case "USB_AUDIO_NOT_READY": status = "USB 音频未就绪，暂不能接待"
        case "HELPER_MISSING": status = "缺少电话音频组件"
        default: status = "本地接待未就绪"
        }
        if autoCallStatus != status { autoCallStatus = status }
        let key = state + "|" + reason
        if lastLocalReceptionBlock != key {
            lastLocalReceptionBlock = key
            log(.info, .call, "本地接待暂未启动", details: ["reason": reason, "state": state])
        }
    }

    func reactToLocalReception(_ state: String) {
        previousObservedPhoneState = state
        if state == "IDLE" {
            if localCallAudioRequested && (liveVoiceActive || liveVoiceStarting) { stopLiveVoice() }
            localCallAudioRequested = false
            automaticAnswerRequested = false; automaticAnswerAcknowledged = false
            automaticAnswerSession = ""; automaticOffhookSequence = 0
            localRingSession = ""; localRingSequence = 0
            manualLocalRingSession = ""; manualLocalRingSequence = 0
            localAudioAttemptedForRing = false
            autoCallState.reset()
            if let reason = localReceptionBlock(requireAutoAnswer: true) {
                reportLocalReceptionBlock(reason, state: state)
            } else {
                lastLocalReceptionBlock = ""
                if autoCallStatus != "离线接待就绪" { autoCallStatus = "离线接待就绪" }
            }
            return
        }
        if state == "RINGING" {
            if let reason = localReceptionBlock(requireAutoAnswer: true) {
                reportLocalReceptionBlock(reason, state: state)
                return
            }
            lastLocalReceptionBlock = ""
            guard bridgeCursor.lastSequence > 0, !bridgeCursor.session.isEmpty,
                  !answerCallBusy, !liveVoiceActive, !liveVoiceStarting,
                  !automaticAnswerRequested, !automaticAnswerAcknowledged,
                  !LocalPickupPolicy.matchesRing(session: bridgeCursor.session,
                      sequence: bridgeCursor.lastSequence, ringSession: manualLocalRingSession,
                      ringSequence: manualLocalRingSequence),
                  !(localRingSession == bridgeCursor.session && localRingSequence == bridgeCursor.lastSequence) else { return }
            localRingSession = bridgeCursor.session
            localRingSequence = bridgeCursor.lastSequence
            localAudioAttemptedForRing = false
            localReceptionText.removeAll()
            autoCallStatus = "本地引擎就绪，正在请求接听"
            answerIncomingPhoneCall(automatic: true)
            return
        }
        guard state == "OFFHOOK", !localAudioAttemptedForRing, !localCallAudioRequested,
              !liveVoiceActive, !liveVoiceStarting else { return }
        let manual = LocalPickupPolicy.matchesConnectedCall(
            session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
            ringSession: manualLocalRingSession, ringSequence: manualLocalRingSequence)
        let automatic = LocalPickupPolicy.matchesConnectedCall(
            session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
            ringSession: localRingSession, ringSequence: localRingSequence) &&
            (automaticAnswerAcknowledged || (!useShizukuWiFi && automaticAnswerRequested))
        guard manual || automatic else { return }
        if let reason = localReceptionBlock(requireAutoAnswer: !manual) {
            reportLocalReceptionBlock(reason, state: state)
            return
        }
        lastLocalReceptionBlock = ""
        if automaticAnswerAcknowledged && automaticAnswerSession == bridgeCursor.session {
            automaticOffhookSequence = bridgeCursor.lastSequence
        }
        // Explicit Mac pickup permits AI audio on this observed ring only,
        // but does not grant automatic hangup or automatic recording ownership.
        localAudioAttemptedForRing = true
        localCallAudioRequested = true
        localReceptionText.removeAll()
        autoCallStatus = "已接通，正在建立本地接待"
        log(.info, .call, "启动本地接待", details: ["mode": manual ? "MANUAL_PICKUP" : "AUTO_PICKUP"])
        startLiveVoice()
    }
}
#endif
