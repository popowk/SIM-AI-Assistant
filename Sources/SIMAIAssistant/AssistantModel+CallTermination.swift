#if os(macOS)
import Foundation
import SIMAICore

@MainActor
extension AssistantModel {
    /// A brief WebKit capture interruption must not hang up a caller.
    /// Android independently verifies both the originating bridge session
    /// and the exact OFFHOOK sequence before accepting the hang-up request.
    func scheduleAutomaticHangupAfterVoiceEnds() {
        guard !userStoppedReceptionForCall, automaticAnswerAcknowledged && autoVoiceCaptureObserved &&
              livePhoneState == "OFFHOOK" &&
              embeddedVoiceBrowser.voiceSessionActuallyEnded &&
              !autoHangupAttempted, voiceRecoveryDeadline == nil else { return }
        guard scheduledVoiceEndGeneration != voiceStopCheckGeneration else { return }
        voiceStopCheckGeneration += 1
        let generation = voiceStopCheckGeneration
        scheduledVoiceEndGeneration = generation
        autoCallStatus = "Voice 已停止采集；正在确认是否结束电话（4 秒保护）"
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self else { return }
            defer {
                if self.scheduledVoiceEndGeneration == generation {
                    self.scheduledVoiceEndGeneration = nil
                }
            }
            guard self.voiceStopCheckGeneration == generation,
                  self.automaticAnswerAcknowledged,
                  self.livePhoneState == "OFFHOOK", self.voiceRecoveryDeadline == nil else { return }
            // Synchronize once; Voice could have resumed during this pause.
            self.embeddedVoiceBrowser.checkMicrophoneCapture()
            guard self.voiceStopCheckGeneration == generation,
                  !self.embeddedVoiceCaptureActive,
                  self.embeddedVoiceBrowser.voiceSessionActuallyEnded else { return }
            self.requestAutomaticHangup(reason: "VOICE_CAPTURE_ENDED")
        }
    }

    private func isCurrentAutomaticHangup(_ id: UUID, session: String, sequence: Int) -> Bool {
        autoHangupRequestID == id && !userStoppedReceptionForCall &&
            automaticAnswerAcknowledged && automaticAnswerSession == session &&
            automaticOffhookSequence == sequence &&
            AutomaticHangupPolicy.matchesConnectedCall(
                state: livePhoneState, session: bridgeCursor.session, sequence: bridgeCursor.lastSequence,
                expectedSession: session, expectedSequence: sequence)
    }

    func requestAutomaticHangup(reason: String) {
        guard AutomaticHangupPolicy.mayRequest(
            userStoppedReception: userStoppedReceptionForCall,
            automaticAnswerAcknowledged: automaticAnswerAcknowledged,
            requestInProgress: autoHangupBusy,
            alreadyAttempted: autoHangupAttempted,
            phoneState: livePhoneState,
            offhookSequence: automaticOffhookSequence,
            answerSession: automaticAnswerSession,
            currentBridgeSession: bridgeCursor.session
        ), automaticOffhookSequence == bridgeCursor.lastSequence else {
            return
        }
        let requestID = UUID()
        autoHangupRequestID = requestID
        autoHangupBusy = true
        autoHangupAttempted = true
        let expectedSession = automaticAnswerSession
        let expectedSequence = automaticOffhookSequence
        let adb = selectedADBPath
        let existingLink = bridgeLink
        autoCallStatus = reason == "GPT_BIDIRECTIONAL_PCM_SILENCE" || reason == "CALLER_PCM_SILENCE"
            ? "持续静默，正在请求手机挂断自动接听的电话……"
            : "Voice 已结束，正在请求手机挂断自动接听的电话……"
        log(.info, .call, "已触发 Voice 自动挂断保护",
            details: ["trigger": reason, "guard": "AUTO_ANSWER_SESSION_SEQUENCE"])
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.autoHangupRequestID == requestID {
                    self.autoHangupRequestID = nil
                    self.autoHangupBusy = false
                }
            }
            guard self.isCurrentAutomaticHangup(requestID, session: expectedSession,
                sequence: expectedSequence) else { return }
            if self.useShizukuWiFi {
                guard let transport = self.shizukuTransport else { return }
                do {
                    let (status, data) = try await transport.request("/call/hangup", method: "POST", session: expectedSession, sequence: expectedSequence)
                    guard self.isCurrentAutomaticHangup(requestID, session: expectedSession,
                        sequence: expectedSequence) else { return }
                    let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    self.autoCallStatus = status == 200 && result?["result"] as? String == "hangup_requested"
                        ? "Shizuku 自动挂断请求成功" : "Shizuku 自动挂断未确认"
                } catch {
                    guard self.isCurrentAutomaticHangup(requestID, session: expectedSession,
                        sequence: expectedSequence) else { return }
                    self.autoCallStatus = "Shizuku 自动挂断请求失败"
                }
                return
            }
            var link = existingLink
            var temporary = false
            if link == nil {
                let opened = await Task.detached(priority: .utility) {
                    ADBInspector.openBridge(at: adb)
                }.value
                link = opened.link
                temporary = link != nil
            }
            defer {
                if temporary, let link {
                    Task.detached(priority: .utility) {
                        ADBInspector.closeBridge(at: adb, link: link)
                    }
                }
            }
            // Never send a termination request for a call which has already
            // changed on Mac, or after losing its original Android session.
            guard self.isCurrentAutomaticHangup(requestID, session: expectedSession,
                sequence: expectedSequence) else { return }
            guard let link,
                  let url = URL(string: "http://127.0.0.1:\(link.localPort)/call/hangup") else {
                self.autoCallStatus = "自动挂断未确认：手机连接不可用"
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
            request.setValue(expectedSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
            request.setValue(String(expectedSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 5
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            var result = "HANGUP_HTTP_UNAVAILABLE"
            do {
                let (body, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                if status == 200 && json?["result"] as? String == "hangup_requested" {
                    result = "HANGUP_REQUESTED"
                } else {
                    result = "HANGUP_HTTP_REJECTED"
                }
            } catch {
                // Never fall back to an unguarded system end-call command.
                result = "HANGUP_HTTP_UNAVAILABLE"
            }
            guard self.isCurrentAutomaticHangup(requestID, session: expectedSession,
                sequence: expectedSequence) else { return }
            self.log(result == "HANGUP_REQUESTED" ? .info : .warn,
                     .call, "手机端 Voice 自动挂断结果",
                     details: ["result": result, "trigger": reason])
            if result == "HANGUP_REQUESTED" {
                self.autoCallStatus = "已向手机发送挂断请求，等待 Android 确认 IDLE"
                if self.liveVoiceActive || self.liveVoiceStarting {
                    self.stopLiveVoice()
                }
                self.restoreAutomaticGPTOutput(forceInput: true, userRequested: false)
                self.pollLiveBridge()
            } else {
                self.autoCallStatus = "Voice 已结束，但自动挂断未成功；请点击「挂断电话」或在手机上手动挂断"
            }
        }
    }

    var manualTerminationBusy: Bool {
        manualTerminationRequest?.matches(state: livePhoneState, session: bridgeCursor.session,
            sequence: bridgeCursor.lastSequence) == true
    }

    /// Manual hangup or rejection, bound to the current authenticated event.
    /// Never issue a second, unguarded system command after an uncertain reply.
    func hangupCurrentCall() {
        guard !manualTerminationBusy, !autoHangupBusy else { return }
        let expectedState = livePhoneState
        let expectedSession = bridgeCursor.session
        let expectedSequence = bridgeCursor.lastSequence
        guard let request = ManualCallTermination(state: expectedState,
            session: expectedSession, sequence: expectedSequence) else {
            autoCallStatus = "电话状态未确认，请在手机上操作"
            return
        }
        let endpoint = expectedState == "RINGING" ? "/call/reject" : "/call/hangup"
        let wifi = useShizukuWiFi
        let path = selectedADBPath
        let existingLink = bridgeLink
        let transport = shizukuTransport
        let stillCurrent: (AssistantModel) -> Bool = { model in
            model.useShizukuWiFi == wifi && model.manualTerminationRequest == request &&
                request.matches(state: model.livePhoneState, session: model.bridgeCursor.session,
                    sequence: model.bridgeCursor.lastSequence)
        }
        stopReceptionForCurrentCall()
        manualTerminationRequest = request
        autoCallStatus = "正在结束当前电话……"
        Task { [weak self] in
            guard let self else { return }
            var temporaryLink: ADBBridgeLink?
            defer {
                if self.manualTerminationRequest == request { self.manualTerminationRequest = nil }
                if let link = temporaryLink {
                    Task.detached(priority: .utility) { ADBInspector.closeBridge(at: path, link: link) }
                }
            }
            guard stillCurrent(self) else { return }
            do {
                let status: Int
                let data: Data
                if wifi {
                    guard let transport else { throw URLError(.notConnectedToInternet) }
                    (status, data) = try await transport.request(endpoint, method: "POST", session: expectedSession, sequence: expectedSequence)
                } else {
                    if existingLink == nil {
                        temporaryLink = await Task.detached(priority: .utility) {
                            ADBInspector.openBridge(at: path)
                        }.value.link
                    }
                    guard stillCurrent(self) else { return }
                    guard let link = existingLink ?? temporaryLink,
                          let url = URL(string: "http://127.0.0.1:\(link.localPort)\(endpoint)") else {
                        throw URLError(.notConnectedToInternet)
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 3
                    request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
                    request.setValue(expectedSession, forHTTPHeaderField: "X-SIMAI-Expected-Session")
                    request.setValue(String(expectedSequence), forHTTPHeaderField: "X-SIMAI-Expected-Sequence")
                    request.setValue("0", forHTTPHeaderField: "Content-Length")
                    let config = URLSessionConfiguration.ephemeral
                    config.connectionProxyDictionary = [:]
                    let session = URLSession(configuration: config)
                    defer { session.invalidateAndCancel() }
                    let (body, response) = try await session.data(for: request)
                    status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    data = body
                }
                guard stillCurrent(self) else { return }
                let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let accepted = status == 200 && result?["result"] as? String == "hangup_requested"
                self.autoCallStatus = accepted ? "已请求结束电话，等待手机确认" : "挂断未确认，请在手机上操作"
                if accepted {
                    self.pollLiveBridge()
                    // Keep the same-call request gate until a new phone state
                    // arrives or the bounded confirmation window expires.
                    do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                    catch { return }
                    guard stillCurrent(self) else { return }
                    self.autoCallStatus = "手机尚未确认电话结束，请检查手机或重试"
                }
            } catch {
                guard stillCurrent(self) else { return }
                self.autoCallStatus = "挂断请求失败，请在手机上操作"
            }
            self.pollLiveBridge()
        }
    }
}
#endif
