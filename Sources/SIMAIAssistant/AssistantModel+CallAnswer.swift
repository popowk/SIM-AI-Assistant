#if os(macOS)
import Foundation
import SIMAICore

@MainActor
extension AssistantModel {
    /// Require same Android ring before acknowledging a private-file request.
    private func recordPrivateAutomaticAnswer(expectedSession: String, expectedSequence: Int, viaWiFi: Bool = false) -> Bool {
        guard CallAnswerReplyPolicy.matches(state: livePhoneState, session: bridgeCursor.session,
            sequence: bridgeCursor.lastSequence, ringSession: expectedSession,
            ringSequence: expectedSequence) else { return false }
        automaticAnswerRequested = true
        automaticAnswerAcknowledged = true
        automaticAnswerSession = expectedSession
        autoCallState.markAnswerAttempted()
        autoVoiceCaptureObserved = autoVoiceCaptureObserved || embeddedVoiceCaptureActive
        answerCallStatus = viaWiFi ? "Shizuku 接听请求已确认" : "Android 已通过独立私有通道请求接听；正在确认 OFFHOOK"
        log(.info, .call, viaWiFi ? "Shizuku 安全 Wi-Fi 接听请求成功" : "Android 独立私有通道接听请求成功",
            details: ["result": viaWiFi ? "SHIZUKU_ANSWER_REQUESTED" : "ANSWER_FALLBACK_REQUESTED"])
        if livePhoneState == "OFFHOOK" {
            automaticOffhookSequence = bridgeCursor.lastSequence
            reactToAutomaticCallState("OFFHOOK")
        }
        return true
    }

    /// Ignore stale results even if a newer request has already begun.
    private func isCurrentAnswerRequest(_ requestID: UUID, session: String, sequence: Int) -> Bool {
        answerRequestID == requestID && CallAnswerReplyPolicy.matches(
            state: livePhoneState, session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
            ringSession: session, ringSequence: sequence)
    }

    /// User-authorized phone-answer request (manually or automatically). The Android
    /// Companion re-checks its own call state, refuses all non-ringing calls,
    /// and requires separate ANSWER_PHONE_CALLS permission.
    func answerIncomingPhoneCall(automatic: Bool = false) {
        guard !answerCallBusy && !adbInstalling, !manualTerminationBusy, livePhoneState == "RINGING",
              !bridgeCursor.session.isEmpty, bridgeCursor.lastSequence > 0 else { return }
        if automatic {
            guard autoCallEnabled, automaticReceptionAllowed() else { return }
            let engineReady = (localReceptionEnabled || localFallbackForCurrentRing)
                ? (localSpeechApproved && localReceptionReady && localReceptionEngine?.isReady == true &&
                   localRingSession == bridgeCursor.session && localRingSequence == bridgeCursor.lastSequence)
                : (voiceSessionPrepared && incomingPreflightPassed && useEmbeddedVoiceBrowser &&
                   embeddedVoiceBrowser.microphoneActive && embeddedVoiceBrowser.isolatedMicrophoneReady &&
                   (!isolatedChatGPTOutputEnabled || (embeddedVoiceBrowser.isolatedOutputReady && isSystemOutputSafeForIsolatedReturn())))
            guard engineReady, phoneAudioTransportReady else {
                autoCallStatus = "语音引擎或所选电话音频通道未就绪，不自动接听"
                return
            }
            automaticAnswerRequested = true
            automaticAnswerAcknowledged = false
            // Preserve the ring's session ownership through HTTP failure,
            // so a later IDLE always closes Voice and releases the mic.
            automaticAnswerSession = ""
            automaticOffhookSequence = 0
            autoVoiceCaptureObserved = embeddedVoiceCaptureActive
            autoHangupAttempted = false
            autoCallState.markAnswerAttempted()
        }
        let requestID = UUID()
        answerRequestID = requestID
        answerCallBusy = true
        answerCallStatus = "正在接听…"
        log(.info, .call, "已请求接听电话", details: ["mode": automatic ? "AUTO" : "MANUAL", "transport": useShizukuWiFi ? "WIFI" : "USB"])
        let expectedRingSession = bridgeCursor.session
        let expectedRingSequence = bridgeCursor.lastSequence
        if !automatic && (localReceptionEnabled || localFallbackForCurrentRing) {
            manualLocalRingSession = expectedRingSession
            manualLocalRingSequence = expectedRingSequence
            localAudioAttemptedForRing = false
        }
        let existingLink = bridgeLink
        let path = selectedADBPath
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.answerRequestID == requestID {
                    self.answerRequestID = nil
                    self.answerCallBusy = false
                }
            }
            guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                sequence: expectedRingSequence) else { return }

            if automatic && (!self.autoCallEnabled || !self.automaticReceptionAllowed()) {
                self.automaticAnswerRequested = false
                return
            }
            if self.useShizukuWiFi {
                guard let transport = self.shizukuTransport,
                      self.bridgeCursor.session == expectedRingSession,
                      self.bridgeCursor.lastSequence == expectedRingSequence,
                      self.livePhoneState == "RINGING" else {
                    self.answerCallStatus = "来电已变化或无线连接不可用"
                    return
                }
                do {
                    let (http, body) = try await transport.request("/call/answer", method: "POST", session: expectedRingSession, sequence: expectedRingSequence, manualAnswer: !automatic)
                    guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                        sequence: expectedRingSequence) else { return }
                    let parsed = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                    if http == 200 && parsed?["result"] as? String == "answer_requested" {
                        if automatic { _ = self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession, expectedSequence: expectedRingSequence, viaWiFi: true) }
                        self.answerCallStatus = "Shizuku 接听请求成功，等待 OFFHOOK"
                        self.log(.info, .call, "已通过安全 Wi-Fi 请求接听", details: ["result": "SHIZUKU_ANSWER_REQUESTED"])
                    } else {
                        if automatic { self.automaticAnswerRequested = http == 202 }
                        let raw = parsed?["error"] as? String ?? ""
                        let known = ["shizuku_audio_not_ready", "PERMISSION_REQUIRED", "RING_CHANGED", "RING_EXPIRED", "SIM_CALL_CONFLICT", "ANSWER_IN_PROGRESS", "ANSWER_UNAVAILABLE", "SHIZUKU_ANSWER_FAILED", "forbidden", "missing_call_guard"]
                        let reason = known.contains(raw) ? raw : "UNKNOWN"
                        switch reason {
                        case "shizuku_audio_not_ready": self.answerCallStatus = "音频未就绪，暂不自动接听"
                        case "PERMISSION_REQUIRED": self.answerCallStatus = "手机缺少接听权限"
                        case "RING_CHANGED", "RING_EXPIRED": self.answerCallStatus = "来电已变化或超时"
                        case "SIM_CALL_CONFLICT": self.answerCallStatus = "双卡通话冲突，请在手机接听"
                        case "ANSWER_IN_PROGRESS": self.answerCallStatus = "手机正在接听"
                        default: self.answerCallStatus = "接听未确认（HTTP \(http)）"
                        }
                        self.log(.warn, .call, "无线接听未确认", details: ["httpStatus": "\(http)", "reason": reason])
                    }
                } catch {
                    guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                        sequence: expectedRingSequence) else { return }
                    if automatic { self.automaticAnswerRequested = false }
                    self.answerCallStatus = "无线接听请求失败"
                    self.log(.warn, .call, "无线接听请求失败", details: ["diagnosis": (error as? WiFiControlError)?.rawValue ?? "UNKNOWN"])
                }
                return
            }

            // On the new Companion or when status uses ADB_FILE (e.g. during vivo ringing),
            // use the local guarded shell answer directly to avoid a 3s+ HTTP timeout.
            if automatic, self.bridgeUsingFileFallback,
               let existingLink {
                self.log(.info, .call, "HTTP 状态不稳定，优先使用本地受控 Shell 接听",
                         details: ["diagnosis": "ANSWER_ORDERED_BROADCAST_FIRST"])
                let result = await Task.detached(priority: .userInitiated) {
                    ADBInspector.answerRingingViaPrivateLocalShell(
                        at: path, expectedSession: expectedRingSession,
                        expectedSequence: expectedRingSequence, expectedSerial: existingLink.serial)
                }.value
                guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                    sequence: expectedRingSequence) else { return }
                self.log(.info, .call, "手机端广播接听回执", details: ["result": result])
                if result == "ANSWER_FALLBACK_REQUESTED" {
                    _ = self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession,
                        expectedSequence: expectedRingSequence)
                    return
                }
                if ["ANSWER_FALLBACK_PERMISSION_REQUIRED", "ANSWER_FALLBACK_RING_CHANGED",
                    "ANSWER_FALLBACK_WORKER_INACTIVE", "ANSWER_FALLBACK_IN_PROGRESS"].contains(result) {
                    self.automaticAnswerRequested = result == "ANSWER_FALLBACK_IN_PROGRESS"
                    self.answerCallStatus = "手机接听状态：" + result
                    return
                }
            }
            // Regression correction from the verified v0.4.21 path: never
            // reuse a potentially stale/blocked polling TCP forward to answer
            // a cellular call. Create a distinct authenticated ADB forward.
            let dedicated = await Task.detached(priority: .userInitiated) {
                ADBInspector.openBridge(at: path)
            }.value.link
            let temporaryLink = dedicated
            defer {
                if let disposable = temporaryLink {
                    Task.detached(priority: .utility) {
                        ADBInspector.closeBridge(at: path, link: disposable)
                    }
                }
            }
            guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                sequence: expectedRingSequence) else { return }
            guard let link = dedicated ?? existingLink else {
                if automatic { self.automaticAnswerRequested = false }
                self.answerCallStatus = "无法连接手机电话监听服务；请确认 Companion 已启动且只有一台已授权手机"
                self.log(.warn, .system, "手动接听未建立手机桥接",
                         details: ["reason": "MANUAL_ANSWER_BRIDGE_UNAVAILABLE"])
                return
            }
            self.log(.info, .call, "已选择接听专用 ADB 转发通道",
                     details: ["diagnosis": dedicated == nil
                        ? "ANSWER_SHARED_BRIDGE_ONLY" : "ANSWER_DEDICATED_BRIDGE"])
             guard let url = URL(string: "http://127.0.0.1:\(link.localPort)/call/answer") else {
                self.answerCallStatus = "本地接听请求地址无效"
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 3
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            request.setValue(expectedRingSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
            request.setValue(String(expectedRingSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.timeoutIntervalForRequest = 3
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            // Restore the successfully tested v0.4.21 order:
            // 1. a fresh authenticated ADB HTTP answer request;
            // 2. independent guarded Android fallback only if the fresh
            // transport fails and the same ring is still active.
            // A file fallback can consume an entire ringtone window while
            // emitting NO_ACK; never run it *before* this HTTP call.
            self.log(.info, .call, "尝试已验证的 HTTP 直接接听路径",
                     details: ["diagnosis": "ANSWER_HTTP_FIRST"])
            do {
                let (body, response) = try await session.data(for: request)
                guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                    sequence: expectedRingSequence) else { return }
                let http = (response as? HTTPURLResponse)?.statusCode ?? 0
                // Only these fixed status codes are interpreted. Never log
                // raw server responses, phone identifiers, or bearer tokens.
                let parsed = (try? JSONSerialization.jsonObject(with: body))
                    as? [String: Any]
                if http == 200 && parsed?["result"] as? String == "answer_requested" {
                    if automatic {
                        self.automaticAnswerAcknowledged = true
                        self.automaticAnswerSession = self.bridgeCursor.session
                        self.autoCallState.markAnswerAttempted()
                        self.autoVoiceCaptureObserved =
                            self.autoVoiceCaptureObserved || self.embeddedVoiceCaptureActive
                        if self.livePhoneState == "OFFHOOK" {
                            self.automaticOffhookSequence = self.bridgeCursor.lastSequence
                            if !self.embeddedVoiceCaptureActive &&
                               self.autoVoiceCaptureObserved &&
                               self.embeddedVoiceBrowser.voiceSessionActuallyEnded {
                                self.scheduleAutomaticHangupAfterVoiceEnds()
                            }
                        }
                    }
                    self.answerCallStatus = "已向 Android 发出接听请求；请确认手机状态转为 OFFHOOK，再启动 GPT 音频"
                    self.log(.info, .system, "用户主动请求接听当前响铃电话",
                             details: ["result": "ANSWER_REQUESTED"])
                } else {
                    if automatic { self.automaticAnswerRequested = http == 202 }
                    switch http {
                    case 202:
                        self.answerCallStatus = "手机端接听 API 仍在执行，等待 OFFHOOK，不重复接听"
                    case 403:
                        self.answerCallStatus = "手机拒绝接听：请在 Companion 授权「接听电话」"
                    case 404:
                        self.answerCallStatus = "手机 Companion 不支持电话接听接口，请通过一键更新安装内置最新版"
                    case 409:
                        self.answerCallStatus = "手机当前并未响铃；不会接听其它通话"
                    case 503:
                        self.answerCallStatus = "手机系统暂不允许外部接听，请在手机屏幕上手动点击接听"
                    default:
                        self.answerCallStatus = "接听请求未成功；请在手机上检查通话状态"
                    }
                    self.log(.warn, .system, "Android 拒绝接听请求",
                             details: ["reason": "MANUAL_ANSWER_REJECTED",
                                       "http": "\(http)"])
                }
            } catch {
                guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                    sequence: expectedRingSequence) else { return }
                // The direct fresh-forward HTTP command failed. Only now try
                // a single session/sequence-guarded Android-local fallback.
                // Never send arbitrary headset keys or answer another ring.
                if automatic && !expectedRingSession.isEmpty &&
                   expectedRingSequence > 0 {
                    let result = await Task.detached(priority: .userInitiated) {
                        ADBInspector.answerRingingViaPrivateLocalShell(
                            at: path, expectedSession: expectedRingSession,
                            expectedSequence: expectedRingSequence,
                            expectedSerial: link.serial)
                    }.value
                    guard self.isCurrentAnswerRequest(requestID, session: expectedRingSession,
                        sequence: expectedRingSequence) else { return }
                    if result == "ANSWER_FALLBACK_REQUESTED" &&
                       self.recordPrivateAutomaticAnswer(expectedSession: expectedRingSession, expectedSequence: expectedRingSequence) {
                        return
                    }
                    self.automaticAnswerRequested = false
                    self.answerCallStatus = result == "ANSWER_FALLBACK_PERMISSION_REQUIRED"
                        ? "Android 未授予接听电话权限；请在手机 Companion 中允许电话权限"
                        : result == "ANSWER_FALLBACK_WORKER_INACTIVE"
                            ? "Android 私有接听服务未运行；需要恢复手机端监听服务"
                            : result == "ANSWER_FALLBACK_RING_CHANGED"
                                ? "这通来电已结束或改变，安全取消迟到的接听命令"
                                : "接听转发失败，Android 本机路径也未确认；本次未自动接听"
                    self.log(.warn, .call, "电话接听双路径失败",
                             details: ["reason": "MANUAL_ANSWER_TIMEOUT",
                                       "fallback": result,
                                       "httpErrorDomain": (error as NSError).domain,
                                       "httpErrorCode": "\((error as NSError).code)",
                                       "transport": self.bridgeUsingFileFallback ? "ADB_FILE" : "ADB_HTTP"])
                } else {
                    if automatic { self.automaticAnswerRequested = false }
                    self.answerCallStatus =
                        "手机接听接口超时或连接中断；请核对手机当前状态"
                    self.log(.warn, .system, "人工接听请求网络失败",
                             details: ["reason": "MANUAL_ANSWER_TIMEOUT"])
                }
            }
        }
    }
}
#endif
