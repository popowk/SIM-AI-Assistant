#if os(macOS)
import Foundation
import AppKit
import AVFoundation
import Network
import SIMAICore

@MainActor
extension AssistantModel {
    func startLiveSyncTimer() {
        guard bridgeTimer == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.bridgeTimer != nil else { return }
                self.recoverAfterMacWake()
            }
        }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.bridgeTimer != nil else { return }
                self.consumeNetworkRecoveryIfNeeded()
                if self.useShizukuWiFi {
                    self.autoDiscoverWiFiCompanionIfNeeded()
                } else {
                    self.autoInspectADBIfNeeded()
                }
                self.pollLiveBridge()
                self.refreshPendingBlackHoleInstall()
                self.checkEmbeddedVoiceHealth()
                self.checkIsolatedReturnSafety()
                self.expirePendingWebhookRestore()
                self.expirePendingAPKVerification()
                let uptime = ProcessInfo.processInfo.systemUptime
                if uptime >= self.nextIdleMaintenanceAt {
                    self.nextIdleMaintenanceAt = uptime + 5
                    self.checkHealthAlerts()
                    self.drainCallWebhookIfNeeded()
                    self.maintainRecordingsIfNeeded()
                    self.maintainLogsIfNeeded()
                    self.maintainUpdateBackupsIfNeeded()
                    self.checkAutomaticUpdateIfNeeded()
                }
                self.checkIdleOwnedVoiceCleanup()
            }
        }
        timer.tolerance = 0.1
        bridgeTimer = timer
        // Keep monitoring while AppKit tracks the status menu or a window drag.
        RunLoop.main.add(timer, forMode: .common)
        let monitor = NWPathMonitor()
        networkPathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let monitor else { return }
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.bridgeTimer != nil else { return }
                // A satisfied-to-satisfied route/interface change is also a
                // recovery hint (e.g. switching Wi-Fi while Ethernet/VPN stays up).
                guard self.networkPathMonitor === monitor else { return }
                self.networkRecoverySignal.observe(available: available, pathChanged: true)
                if available { self.consumeNetworkRecoveryIfNeeded() }
            }
        }
        monitor.start(queue: .main)
        // Never race two independent "adb devices" launches on startup.
        // Bridge connection begins once the initial authorized-device scan
        // returns, after the Android monitor gets one bounded warm-up.
        if autoADBDetectionEnabled && !useShizukuWiFi {
            autoInspectADBIfNeeded(force: true)
        } else {
            pollLiveBridge()
        }
    }


    /// A path change is a retry hint, never proof of phone connectivity.
    /// Defer while a call or request owns the transport. A failed poll or
    /// the next idle tick can consume the pending hint.
    private func consumeNetworkRecoveryIfNeeded() {
        guard useShizukuWiFi, liveSyncEnabled, wifiCredentials != nil else {
            networkRecoverySignal.clearPending()
            return
        }
        let eligible = !wifiDirectActive && !bridgeBusy && !liveVoiceStarting && !liveVoiceActive &&
            !answerCallBusy && !adbInstalling && !wifiTrustImporting &&
            livePhoneState != "RINGING" && livePhoneState != "OFFHOOK"
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextNetworkRecoveryAttempt, wirelessRecovery.canProbe(at: now),
              networkRecoverySignal.takeIfReady(eligible: eligible) else { return }
        nextNetworkRecoveryAttempt = now + 5
        resetBridgeRetry()
        nextWiFiDiscoveryAttempt = 0
        // Try an already discovered matching address before rebuilding Bonjour,
        // which clears its candidates. Never invalidate an active call.
        autoDiscoverWiFiCompanionIfNeeded(networkRestored: true)
        log(.info, .call, "Mac 网络路径变化，重新探测已信任手机")
        pollLiveBridge()
    }

    private func checkIdleOwnedVoiceCleanup() {
        guard let deadline = idleOwnedVoiceCleanupAfter, ProcessInfo.processInfo.systemUptime >= deadline,
              livePhoneState == "IDLE", !liveVoiceActive, !liveVoiceStarting,
              !incomingVoicePending, !incomingPreflightRunning else { return }
        idleOwnedVoiceCleanupAfter = nil
        // Only clean up a page owned by a completed automated call. Do not
        // unload manually opened login/debug windows or healthy warm pages.
        guard useEmbeddedVoiceBrowser, !embeddedVoiceWindowOpenedByUser,
              embeddedVoiceBrowser.loaded, !embeddedVoiceBrowser.voiceSessionActuallyEnded else { return }
        embeddedVoiceBrowser.releaseForIdle()
        if autoCallEnabled { embeddedVoiceBrowser.loadIfNeeded() }
        log(.warn, .audio, "通话结束后网页采集仍未释放，已重新初始化空闲网页",
            details: ["stage": "IDLE_VOICE_CAPTURE_CLEANUP"])
    }

    private func recoverAfterMacWake() {
        nextADBScanAt = 0
        let stale = liveBridgeLastSync.map { Date().timeIntervalSince($0) > 20 } ?? true
        if stale && liveSyncEnabled && (liveVoiceStarting || liveVoiceActive) {
            // PCM recovery owns the existing session and bridge credentials.
            // Do not dismantle its ADB forward or reset call identity on wake.
            log(.info, .call, "Mac 唤醒时电话音频仍在运行，保留原通话连接",
                details: ["stage": "WAKE_PRESERVE_ACTIVE_CALL"])
        } else if stale && liveSyncEnabled {
            closeLiveBridge()
            resetBridgeRetry()
            if useShizukuWiFi {
                wifiDirectActive = false
                shizukuAudioReady = false
                isShizukuReady = false
                connectionTransport = "DISCONNECTED"
                nextWiFiDiscoveryAttempt = 0
            }
            livePhoneState = "未连接"
            liveBridgeStatus = "Mac 唤醒，正在自动检测并恢复来电状态……"
            log(.info, .call, "Mac 唤醒，重建可能过期的电话状态通道")
        }
        if useShizukuWiFi {
            autoDiscoverWiFiCompanionIfNeeded()
        } else {
            autoInspectADBIfNeeded(force: true)
        }
        if liveSyncEnabled { pollLiveBridge() }
    }

    /// Existing phone-event decoder is shared by HTTP and shell-file paths,
    /// so there is exactly one state cursor across transport switches.
    @discardableResult
    func applyBridgeSnapshot(_ snapshot: PhoneBridgeSnapshot, source: String, service: NWEndpoint? = nil) -> Bool {
        guard bridgeCursor.accepts(snapshot),
              snapshot.isFresh(referenceMilliseconds: Int64(Date().timeIntervalSince1970 * 1000),
                               maxAgeMilliseconds: 20_000, maxFutureSkewMilliseconds: 5_000) else { return false }
        if source == "WIFI_DIRECT" { verifiedWiFiService = service }
        consecutivePollFailures = 0
        let priorSession = bridgeCursor.session
        let priorSequence = bridgeCursor.lastSequence
        let priorPhoneState = livePhoneState
        let advancesHeartbeat = bridgeCursor.advancesHeartbeat(snapshot)
        let received = bridgeCursor.consume(snapshot)
        if priorSession != bridgeCursor.session { lastAdvancingPhoneObservation = nil }
        else if advancesHeartbeat { lastAdvancingPhoneObservation = Date() }
        if priorSession != bridgeCursor.session {
            lastAndroidAnswerPermission = nil
            liveCallEvents.removeAll()
            log(.info, .call, "Android 电话状态桥接会话已建立",
                details: ["bridgeSchema": "1", "newSession": "true"])
        }
        if snapshot.state == "RINGING" || snapshot.state == "OFFHOOK" ||
            received.contains(where: { $0.state == "RINGING" || $0.state == "OFFHOOK" }) {
            cancelAppUpdateForCall()
        }
        for event in received {
            let displayTime = Date(timeIntervalSince1970: Double(event.at) / 1000)
                .formatted(date: .omitted, time: .standard)
            liveCallEvents.insert("\(displayTime) · \(event.state)", at: 0)
            liveCallEvents = Array(liveCallEvents.prefix(16))
            log(.info, .call, "收到 Android 实时电话状态",
                details: ["state": event.state, "sequence": "\(event.seq)",
                          "source": source])
        }
        if priorSession != snapshot.session || snapshot.state == "IDLE" ||
            (priorPhoneState == "OFFHOOK" && snapshot.state == "OFFHOOK" && priorSequence != snapshot.seq) ||
            received.contains(where: { $0.state == "IDLE" || $0.state == "RINGING" }) ||
            (snapshot.state == "RINGING" && (observedRingingSession != snapshot.session || observedRingingSequence != snapshot.seq)) {
            currentCallerNumber = nil
        }
        if snapshot.state == "RINGING" || snapshot.state == "OFFHOOK" {
            if let number = CallRecordNumber.validated(snapshot.callerNumber) {
                currentCallerNumber = number
                if snapshot.state == "OFFHOOK", priorSession == snapshot.session {
                    currentCallArchive?.acceptLateCallerNumber(number, session: snapshot.session,
                                                               sequence: snapshot.seq)
                }
            }
        }
        if snapshot.state == "RINGING" &&
           (observedRingingSession != snapshot.session ||
            observedRingingSequence != snapshot.seq) {
            userStoppedReceptionForCall = false
            localFallbackForCurrentRing = false
            observedRingingSession = snapshot.session
            observedRingingSequence = snapshot.seq
            manualPickupFromTrackedRing = false
            manualPickupPCMStarts = 0
            manualPickupPCMRetryAfter = .distantPast
            autoCallState.reset()
            incomingVoiceBlockedUntilIdle = false
            voiceSessionPrepared = false
            incomingVoicePending = false
            incomingPreflightRunning = false
            autoStartedWebVoiceForRing = false
            automaticAnswerRequested = false
            automaticAnswerAcknowledged = false
            automaticAnswerSession = ""
            automaticOffhookSequence = 0
            autoVoiceCaptureObserved = false
            autoHangupRequestID = nil
            autoHangupBusy = false
            autoHangupAttempted = false
            answerRequestID = nil
            answerCallBusy = false

            // No time-based answer before the voice engine is ready.
        }
        if snapshot.state == "IDLE" &&
           received.contains(where: { $0.state == "OFFHOOK" }) {
            log(.warn, .call, "接通与挂机事件延迟到同一轮才收到，已经错过可用的电话 PCM 时间窗",
                details: ["diagnosis": "OFFHOOK_IDLED_BEFORE_POLL"])
        }
        // Track this specific OFFHOOK transition, never reuse a prior call's
        // timestamp. A phone-relative estimate avoids cross-device clock skew.
        if snapshot.state == "OFFHOOK" {
            if observedConnectionSession != snapshot.session || observedConnectionSequence != snapshot.seq {
                observedConnectionSession = snapshot.session
                observedConnectionSequence = snapshot.seq
                let receipt = ProcessInfo.processInfo.systemUptime
                observedConnectionUptime = receipt
                let event = snapshot.events.last { $0.seq == snapshot.seq && $0.state == "OFFHOOK" }
                estimatedConnectionUptime = CallRecordingTiming.estimatedConnectionUptime(
                    eventMilliseconds: event?.at, snapshotMilliseconds: snapshot.updatedAt, receiptUptime: receipt)
            }
        } else {
            observedConnectionSession = ""
            observedConnectionSequence = -1
            observedConnectionUptime = nil
            estimatedConnectionUptime = nil
        }
        let cards = PhoneSIMCard.validated(snapshot.simCards)
        if phoneSIMCards != cards { phoneSIMCards = cards }
        simRoutingSupported = snapshot.simRoutingSupported == true || cards.count > 1
        let slot = snapshot.confirmedSIMSlot
        if confirmedSIMSlot != slot { confirmedSIMSlot = slot }
        if livePhoneState != snapshot.state { livePhoneState = snapshot.state }
        if let pending = manualTerminationRequest,
           !pending.matches(state: snapshot.state, session: snapshot.session, sequence: snapshot.seq) {
            manualTerminationRequest = nil
        }
        liveBridgeLastSync = Date()
        if let granted = snapshot.answerPermissionGranted,
           lastAndroidAnswerPermission != granted {
            lastAndroidAnswerPermission = granted
            log(granted ? .info : .warn, .call,
                granted ? "Android 已确认授予接听电话权限" : "Android 未授予接听电话权限",
                details: ["diagnosis": granted ? "ANSWER_PERMISSION_GRANTED" : "ANSWER_PERMISSION_MISSING"])
        }
        if let result = snapshot.privateAnswerResult,
           let transport = snapshot.lastAnswerTransport,
           let seq = snapshot.privateAnswerSequence, seq > 0 {
            let key = "\(snapshot.session)|\(seq)|\(transport)|\(result)"
            if key != lastAndroidAnswerDiagnostic {
                lastAndroidAnswerDiagnostic = key
                log(.info, .call, "Android 端接听执行阶段",
                    details: ["result": result, "transport": transport, "sequence": "\(seq)"])
            }
        }
        let realStateFresh = snapshot.realPhoneStateAt.map { stamp in
            guard let updated = snapshot.updatedAt else { return false }
            return stamp > 0 && updated >= stamp && updated - stamp < 4000
        } ?? false
        if stateMismatch.observe(session: snapshot.session, sequence: snapshot.seq, cached: snapshot.state,
                actual: snapshot.realPhoneState, fresh: realStateFresh,
                now: ProcessInfo.processInfo.systemUptime) {
            log(.warn, .call, "手机实际通话状态与缓存事件持续不一致",
                details: ["diagnosis": "TELEPHONY_CALLBACK_DELAYED",
                          "actual": snapshot.realPhoneState ?? "UNKNOWN", "cache": snapshot.state])
        }
        if let close = pendingAudioClose {
            let resolution = CallQualityDiagnostics.closeResolution(
                originalSession: close.session, originalSequence: close.sequence,
                snapshot: snapshot, elapsed: ProcessInfo.processInfo.systemUptime - close.at)
            if resolution != .pending {
                pendingAudioClose = nil
                var fields = ["stage": resolution.rawValue]
                if resolution == .normalEnd,
                   let duration = CallQualityDiagnostics.phoneConnectedDurationMs(originalSession: close.session,
                       originalSequence: close.sequence, snapshot: snapshot) {
                    fields["phoneEventConnectedMs"] = String(duration)
                    fields["streamReceivedFrames"] = String(close.rx)
                    fields["streamSentFrames"] = String(close.tx)
                    fields["phoneEventMinusReceivedPCMMs"] = String(duration - close.rx * 20)
                    fields["phoneEventMinusSentPCMMs"] = String(duration - close.tx * 20)
                    fields["timingScope"] = "PHONE_STATE_EVENT_INTERVAL_VS_STREAM_PCM_NOT_PROOF_OF_AUDIO_LOSS"
                }
                log(resolution == .stillConnected ? .warn : .info, .audio,
                    resolution == .normalEnd ? "已确认原通话正常结束" :
                    resolution == .stillConnected ? "音频已断开，但原通话仍接通" : "音频结束原因未能确认",
                    details: fields)
            }
        }
        if source == "WIFI_DIRECT" {
            networkRecoverySignal.clearPending()
            if service == nil && UserDefaults.standard.string(forKey: "simai_companion_wifi_host") != wifiHost {
                UserDefaults.standard.set(wifiHost, forKey: "simai_companion_wifi_host")
            }
            if !wifiDirectActive {
                nextCompanionVersionCheck = 0
                wifiDirectActive = true
            }
            let shizuku = snapshot.shizukuReady == true
            let audioReady = snapshot.shizukuAudioReady == true
            if isShizukuReady != shizuku { isShizukuReady = shizuku }
            if shizukuAudioReady != audioReady { shizukuAudioReady = audioReady }
            let readiness = String(isShizukuReady) + "|" + String(shizukuAudioReady)
            if readiness != lastWiFiReadinessLog {
                lastWiFiReadinessLog = readiness
                log(.info, .call, "无线音频就绪状态变化", details: [
                    "shizuku": String(isShizukuReady), "audio": String(shizukuAudioReady)])
            }
            let pairStatus: String
            if shizukuAudioReady {
                pairStatus = "安全 Wi-Fi 与 Shizuku 音频已就绪"
            } else if snapshot.shizukuAudioStartupStage == "MANAGER_REQUIRED" {
                pairStatus = "Shizuku 音频启动失败；打开手机 Shizuku 后返回 Companion，必要时手动重新授权"
            } else if snapshot.shizukuAudioStartupStage == "PROBE_FAILED" {
                pairStatus = "Shizuku 已绑定；音频能力检测未通过，请导出诊断"
            } else {
                pairStatus = "安全 Wi-Fi 已连接；等待手机 Shizuku 音频服务"
            }
            if wifiPairStatus != pairStatus { wifiPairStatus = pairStatus }
        }
        observeCallHistory(snapshot, events: received)
        if (liveVoiceActive || liveVoiceStarting) && simRoutingSupported && snapshot.state != "IDLE" &&
           ((cards.count > 1 && snapshot.activeSubscriptionId == nil) ||
            (priorPhoneState == "OFFHOOK" && snapshot.state == "OFFHOOK" && priorSequence != snapshot.seq)) {
            stopReceptionForCurrentCall()
            autoCallStatus = "双卡通话身份变化，已停止 AI 接待，请在手机处理"
        }
        reactToAutomaticCallState(snapshot.state)
        if source == "WIFI_DIRECT" { tryPendingWebhookRestore() }
        let transportHealth = source == "WIFI_DIRECT" ? "Shizuku Wi-Fi 模式不使用 ADB" : "ADB 已授权"
        let shellHealth = source == "WIFI_DIRECT" ? "手机端 Shizuku" : "命令正常"
        let forwardHealth = source == "WIFI_DIRECT" ? "TLS 局域网通道" : (source == "ADB_FILE" ? "HTTP 备用路径" : "工作正常")
        let bridgeDetail = source == "ADB_FILE"
            ? "HTTP 连接暂不可靠，已使用 ADB 私有状态快照"
            : (source == "WIFI_DIRECT" ? "Wi-Fi 局域网极速直连中" : "HTTP 状态桥接正常")
        if adbTransportHealth != transportHealth { adbTransportHealth = transportHealth }
        if adbShellHealth != shellHealth { adbShellHealth = shellHealth }
        if adbForwardHealth != forwardHealth { adbForwardHealth = forwardHealth }
        if adbBridgeHealthDetail != bridgeDetail { adbBridgeHealthDetail = bridgeDetail }
        if bridgeConsecutiveFailures > 0 {
            log(.info, .call, "电话状态同步已恢复",
                details: ["failedAttempts": "\(bridgeConsecutiveFailures)",
                          "transport": source])
        }
        resetBridgeRetry()
        startupBridgeGraceUntil = 0
        let bridgeStatus: String
        if source == "WIFI_DIRECT" {
            if !isShizukuReady {
                bridgeStatus = "Shizuku 安全 Wi-Fi 已连接 · Shizuku 未就绪"
            } else if !shizukuAudioReady {
                bridgeStatus = "Shizuku 安全 Wi-Fi 已连接 · 音频未就绪"
            } else {
                bridgeStatus = "Shizuku 安全 Wi-Fi 已连接 · 音频就绪"
            }
        } else if source == "ADB_HTTP" {
            bridgeStatus = "已连接 · USB ADB HTTP 自动同步"
        } else {
            bridgeStatus = "已连接 · ADB 私有状态快照"
        }
        if connectionTransport != source { connectionTransport = source }
        if liveBridgeStatus != bridgeStatus { liveBridgeStatus = bridgeStatus }
        if priorSession != bridgeCursor.session {
            companionVersionRequestID = nil
            nextCompanionVersionCheck = 0
            installedCompanionVersion = "待查询"
            companionPermissions = .init()
        }
        if snapshot.state == "IDLE" { inspectInstalledCompanionVersion(force: false) }
        return true
    }

    private func pollPrivateSnapshot(generation: Int) {
        let adb = selectedADBPath
        let authorizedSerial = bridgeLink?.serial
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                let result = ADBInspector.readPrivateStateSnapshot(
                    at: adb, authorizedSerial: authorizedSerial)
                return result
            }.value
            guard let self else { return }
            guard self.liveSyncEnabled, generation == self.bridgeGeneration else { return }
            self.bridgeBusy = false
            if let snapshot = result.snapshot, self.applyBridgeSnapshot(snapshot, source: "ADB_FILE") {
                self.bridgeUsingFileFallback = true
            } else {
                let reason = result.snapshot == nil ? result.reason : "SNAPSHOT_INVALID_OR_STALE"
                // A slow failed file read must not postpone an already due HTTP probe.
                self.bridgeUsingFileFallback = false
                self.nextHTTPRecoveryAttempt = 0
                self.consecutivePollFailures += 1
                if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                    if self.livePhoneState != "未连接" { self.livePhoneState = "未连接" }
                    if self.connectionTransport != "DISCONNECTED" { self.connectionTransport = "DISCONNECTED" }
                    if self.wifiDirectActive != false { self.wifiDirectActive = false }
                    self.schedulePhoneMonitorWakeIfNeeded(reason: reason)
                    self.noteBridgeFailure(code: reason, domain: "SIMAI.ADBFile")
                } else {
                    self.liveBridgeStatus = "已连接 · 正在同步手机状态（重试 \(self.consecutivePollFailures)/\(self.maxPollFailuresBeforeDisconnect)）"
                }
            }
        }
    }

    func pollLiveBridge() {
        // Realtime PCM has priority over noncritical ADB status polling.
        // The Android audio helper independently detects call hang-up.
        // Resume state sync after the explicit audio preview ends.
        guard !liveVoiceStarting, !liveVoiceActive,
              liveSyncEnabled, !adbInstalling, !bridgeBusy,
              ProcessInfo.processInfo.systemUptime >= bridgeRetryAfter,
              !useShizukuWiFi || wirelessRecovery.canProbe(at: ProcessInfo.processInfo.systemUptime) else { return }
        bridgeBusy = true
        let generation = bridgeGeneration
        let since = bridgeCursor.lastSequence

        if useShizukuWiFi {
            let hint = consecutivePollFailures > 0
                ? wifiCredentials.flatMap { wifiDiscovery.service(host: wifiHost, trustedPin: $0.pin) }
                : nil
            let tryService = wirelessRecovery.useService(available: hint != nil, at: ProcessInfo.processInfo.systemUptime)
            let service = verifiedWiFiService ?? (tryService ? hint : nil)
            let route = service == nil ? "IPV4" : "BONJOUR"
            guard let transport = ShizukuWiFiTransport(host: wifiHost, credentials: wifiCredentials, service: service) else {
                bridgeBusy = false
                if wifiDirectActive { wifiDirectActive = false }
                if shizukuAudioReady { shizukuAudioReady = false }
                if isShizukuReady { isShizukuReady = false }
                let status = wifiCredentials == nil ? "等待无线配对" : "正在自动发现已信任的 Shizuku 手机"
                if liveBridgeStatus != status { liveBridgeStatus = status }
                return
            }
            let started = ProcessInfo.processInfo.systemUptime
            Task { [weak self] in
                guard let self else { return }
                var stage = "REQUEST"
                do {
                    let (status, data) = try await transport.request("/events?since=\(since)")
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration, self.useShizukuWiFi else { return }
                    stage = "HTTP"
                    guard status == 200 else {
                        if status == 403 || status == 401 {
                            throw WiFiControlError.authenticationRejected
                        }
                        throw WiFiControlError.invalidResponse
                    }
                    stage = "DECODE"
                    let snapshot = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
                    stage = "SNAPSHOT"
                    let failures = self.consecutivePollFailures
                    let sessionChanged = self.bridgeCursor.session != snapshot.session
                    guard UUID(uuidString: snapshot.session) != nil,
                          self.applyBridgeSnapshot(snapshot, source: "WIFI_DIRECT", service: service) else {
                        throw URLError(.badServerResponse)
                    }
                    self.bridgeBusy = false
                    if failures > 0 {
                        var fields = self.wirelessRecovery.recovered(at: ProcessInfo.processInfo.systemUptime)
                        fields["failedAttempts"] = String(failures)
                        fields["newSession"] = String(sessionChanged)
                        fields["transport"] = "WIFI_DIRECT"
                        fields["route"] = route
                        self.log(.info, .call, "无线电话状态同步已恢复", details: fields)
                    }
                } catch {
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration, self.useShizukuWiFi else { return }
                    self.bridgeBusy = false
                    self.consecutivePollFailures += 1
                    let now = ProcessInfo.processInfo.systemUptime
                    if self.wifiDirectActive { self.wifiDirectActive = false }
                    if self.shizukuAudioReady { self.shizukuAudioReady = false }
                    if self.isShizukuReady { self.isShizukuReady = false }
                    if self.companionVersionRequestID != nil { self.companionVersionRequestID = nil }
                    self.nextCompanionVersionCheck = 0
                    if self.installedCompanionVersion != "待连接" { self.installedCompanionVersion = "待连接" }
                    if self.companionPermissions != .init() { self.companionPermissions = .init() }
                    if self.lastAndroidAnswerPermission != nil { self.lastAndroidAnswerPermission = nil }
                    let statusFailure = error as? WiFiStatusFailure
                    if let statusFailure { stage = statusFailure.stage }
                    let failure = statusFailure?.cause ?? (error as? WiFiControlError)
                    let rejected = failure == .authenticationRejected
                    self.bridgeRetryAfter = BridgeRetryPolicy.nextWirelessPoll(start: started, now: now,
                        failures: self.consecutivePollFailures, rejected: rejected)
                    let reason = rejected ? "WIFI_AUTH_REJECTED" : (failure?.rawValue ?? "HTTP_OR_SNAPSHOT")
                    self.verifiedWiFiService = nil
                    self.wirelessRecovery.failed(at: now, reason: reason, stage: stage,
                        rejectedUntil: rejected ? self.bridgeRetryAfter : nil, usedService: service != nil)
                    let status = rejected ? "手机拒绝无线认证，请重新配对" :
                        "正在重连 · " + (failure?.errorDescription ?? "无线状态同步失败，请检查手机服务")
                    if rejected {
                        // Do not keep presenting a previously authenticated call state
                        // or delete the user's stored trust on a transient response.
                        if self.wifiPairStatus != status { self.wifiPairStatus = status }
                    }
                    if self.liveBridgeStatus != status { self.liveBridgeStatus = status }
                    if self.consecutivePollFailures == 1 || self.consecutivePollFailures == self.maxPollFailuresBeforeDisconnect ||
                        self.consecutivePollFailures % 15 == 0 || (rejected && self.connectionTransport != "DISCONNECTED") {
                        let fields = self.wirelessRecovery.diagnosticFields(at: now)
                        self.log(.warn, .call, "Shizuku Wi-Fi 状态连接失败", details: [
                            "route": route, "matchingService": String(service != nil || self.wifiDiscovery.service(host: self.wifiHost, trustedPin: transport.credentials.pin) != nil),
                            "diagnosis": reason, "stage": stage, "failedAttempts": String(self.consecutivePollFailures),
                            "elapsedMs": String(Int(max(0, now - started) * 1000)),
                            "sinceFirstFailureMs": fields["sinceFirstFailureMs"] ?? "0"])
                    }
                    if rejected || self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                        if self.connectionTransport != "DISCONNECTED" { self.connectionTransport = "DISCONNECTED" }
                        if self.livePhoneState != "未连接" { self.livePhoneState = "未连接" }
                    }
                    // A full timeout has already paid the retry delay. Check pending path
                    // changes first, then use the normal single-flight gate.
                    if !self.callInProgress && !self.answerCallBusy && !self.wifiTrustImporting {
                        self.consumeNetworkRecoveryIfNeeded()
                        if !self.bridgeBusy && now >= self.bridgeRetryAfter {
                            self.autoDiscoverWiFiCompanionIfNeeded()
                            self.pollLiveBridge()
                        }
                    }
                }
            }
            return
        }

        // Use a working file snapshot without spending 2.5 seconds on a
        // known-broken HTTP forward every poll; periodically probe HTTP again.
        if bridgeUsingFileFallback, bridgeLink != nil, ProcessInfo.processInfo.systemUptime < nextHTTPRecoveryAttempt {
            pollPrivateSnapshot(generation: generation)
        } else {
            pollLiveBridgeViaADB(generation: generation, since: since)
        }
    }

    private func pollLiveBridgeViaADB(generation: Int, since: Int) {
        if let link = bridgeLink {
            Task { [weak self] in
                guard let self else { return }
                var request = URLRequest(url: URL(
                    string: "http://127.0.0.1:\(link.localPort)/events?since=\(since)")!)
                request.httpMethod = "GET"
                request.timeoutInterval = 2.5
                request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
                request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                do {
                    let (data, response) = try await self.directBridgeSession.data(for: request)
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        throw NSError(domain: "SIMAI.ADBBridge.HTTP", code: status)
                    }
                    let snapshot = try JSONDecoder().decode(PhoneBridgeSnapshot.self, from: data)
                    guard self.applyBridgeSnapshot(snapshot, source: "ADB_HTTP") else {
                        throw NSError(domain: "SIMAI.ADBBridge", code: 422)
                    }
                    self.bridgeUsingFileFallback = false
                    self.consecutivePollFailures = 0
                } catch {
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    let adb = self.selectedADBPath
                    let fallback = await Task.detached(priority: .utility) {
                        ADBInspector.readPrivateStateSnapshot(
                            at: adb, authorizedSerial: link.serial)
                    }.value
                    guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                        return
                    }
                    if let snapshot = fallback.snapshot, self.applyBridgeSnapshot(snapshot, source: "ADB_FILE") {
                        self.bridgeUsingFileFallback = true
                        self.nextHTTPRecoveryAttempt = ProcessInfo.processInfo.systemUptime + 8
                    } else {
                        let reason = fallback.snapshot == nil ? fallback.reason : "SNAPSHOT_INVALID_OR_STALE"
                        self.consecutivePollFailures += 1
                        if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                            if self.livePhoneState != "未连接" { self.livePhoneState = "未连接" }
                            if self.connectionTransport != "DISCONNECTED" { self.connectionTransport = "DISCONNECTED" }
                            self.schedulePhoneMonitorWakeIfNeeded(reason: reason)
                            self.noteBridgeFailure(code: reason, domain: "SIMAI.ADBFile")
                            if self.bridgeConsecutiveFailures == 4 {
                                self.inspectBridgeHealth()
                            }
                            if self.bridgeConsecutiveFailures >= 5 &&
                               self.adbTransientMissingScans >= 3 &&
                               ["ADB_NOT_READY", "ADB_ENUMERATION_FAILED",
                                "ADB_ENUMERATION_TIMEOUT"].contains(reason) {
                                self.closeLiveBridge()
                            }
                        } else {
                            self.liveBridgeStatus = "已连接 · 正在同步手机状态（重试 \(self.consecutivePollFailures)/\(self.maxPollFailuresBeforeDisconnect)）"
                        }
                    }
                }
                self.bridgeBusy = false
            }
        } else {
            guard ProcessInfo.processInfo.systemUptime >= nextBridgeForwardAttempt else {
                bridgeBusy = false
                return
            }
            nextBridgeForwardAttempt = ProcessInfo.processInfo.systemUptime + 2
            let path = selectedADBPath
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    ADBInspector.openBridge(at: path)
                }.value
                guard let self else { return }
                guard self.liveSyncEnabled, generation == self.bridgeGeneration else {
                    if let link = result.link {
                        Task.detached(priority: .utility) {
                            ADBInspector.closeBridge(at: path, link: link)
                        }
                    }
                    return
                }
                self.bridgeBusy = false
                if let link = result.link {
                    self.bridgeLink = link
                    self.adbStatus = "ADB 已自动识别 1 台已授权手机"
                    self.adbDiscoveryDescription = ADBInspector.discoveryLabel(at: path)
                    self.adbWasAuthorized = true
                    self.liveBridgeStatus = result.message
                    if self.bridgeConsecutiveFailures == 0 {
                        self.log(.info, .call, "ADB 端口转发连接建立（未读取设备序列号）")
                    }
                    self.pollLiveBridge()
                } else {
                    if self.bridgeConsecutiveFailures == 0 { self.inspectBridgeHealth() }
                    self.consecutivePollFailures += 1
                    if self.consecutivePollFailures >= self.maxPollFailuresBeforeDisconnect {
                        if self.livePhoneState != "未连接" { self.livePhoneState = "未连接" }
                        if self.connectionTransport != "DISCONNECTED" { self.connectionTransport = "DISCONNECTED" }
                        self.noteBridgeFailure(code: "ADB_UNAVAILABLE", domain: "SIMAI.ADB")
                        self.liveBridgeStatus = "\(result.message)；自动重连已退避"
                    }
                }
            }
        }
    }

    func testWiFiConnection() {
        guard canPerformPhoneMaintenance else { return }
        guard useShizukuWiFi else { wifiPingStatus = "当前使用 ADB；请选择 Shizuku Wi-Fi 模式"; return }
        guard !wifiPingTesting, let transport = shizukuTransport else {
            wifiPingStatus = wifiCredentials == nil ? "请先无线配对" : "等待手机连接"; return
        }
        wifiPingTesting = true
        wifiPingStatus = "正在核验 TLS 证书及身份……"
        Task { [weak self] in
            guard let self else { return }
            defer { self.wifiPingTesting = false }
            do {
                let (status, _) = try await transport.request("/ping")
                self.wifiPingStatus = status == 200 ? "手机安全连接成功，正在检测 Shizuku 音频" : "手机信任已失效，请重新无线配对"
                self.log(status == 200 ? .info : .warn, .call, "Shizuku Wi-Fi 安全连接测试", details: ["httpStatus": "\(status)"])
            } catch {
                self.wifiPingStatus = (error as? WiFiControlError)?.errorDescription ?? "无线连接失败，请检查手机服务"
                self.log(.warn, .call, "Shizuku Wi-Fi 安全连接测试失败", details: ["diagnosis": (error as? WiFiControlError)?.rawValue ?? "UNKNOWN"])
            }
            self.resetBridgeRetry(); self.pollLiveBridge()
        }
    }

    func autoDiscoverWiFiCompanionIfNeeded(networkRestored: Bool = false) {
        guard useShizukuWiFi, liveSyncEnabled, !liveVoiceActive, !liveVoiceStarting,
              !answerCallBusy, !bridgeBusy, !adbInstalling, !wifiTrustImporting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        guard !wifiDirectActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard wirelessRecovery.canProbe(at: now) else { return }
        // Give the service endpoint one attempt before rotating a failed IP
        // or discarding the live Bonjour result during a scanner refresh.
        if consecutivePollFailures > 0, let credentials = wifiCredentials, !wifiHost.isEmpty,
           wirelessRecovery.useService(available: wifiDiscovery.service(host: wifiHost, trustedPin: credentials.pin) != nil, at: now) {
            return
        }
        if let credentials = wifiCredentials, now >= nextWiFiDiscoveryAttempt,
           let ip = WiFiDiscoveryCandidate.nextHost(trustedPin: credentials.pin, current: wifiHost,
                failed: consecutivePollFailures >= 1 || networkRestored, candidates: wifiDiscovery.candidates,
                lastVerifiedHost: UserDefaults.standard.string(forKey: "simai_companion_wifi_host")) {
            nextWiFiDiscoveryAttempt = now + 5
            wifiHost = ip
            wifiPairStatus = "已发现信任手机的新地址，正在验证加密连接"
            // The existing wifiHost observer invalidates only the old transport.
            // Keep the certificate, bearer credential and call-event cursor.
            return
        }
        wifiDiscovery.refreshWhileDisconnected(networkRestored: networkRestored)
    }

    func launchShizukuOnPhone() {
        guard canPerformPhoneMaintenance else { return }
        guard !shizukuLaunching, !liveVoiceActive, !liveVoiceStarting,
              livePhoneState != "RINGING", livePhoneState != "OFFHOOK" else { return }
        shizukuLaunching = true
        shizukuStatusMessage = "正在打开官方 Shizuku……"
        let path = selectedADBPath
        let serial = useShizukuWiFi ? nil : bridgeLink?.serial
        let credentials = useShizukuWiFi ? wifiCredentials : nil
        Task { [weak self] in
            let res = await Task.detached(priority: .userInitiated) {
                let res = ADBInspector.openShizukuManager(at: path, serial: serial, trustedWiFi: credentials)
                return res
            }.value
            guard let self else { return }
            self.shizukuLaunching = false
            self.shizukuStatusMessage = (res.success ? "✅ " : "⚠️ ") + res.message
            self.log(.info, .system, self.shizukuStatusMessage)
            self.pollLiveBridge()
        }
    }

    func restartADB() {
        guard canPerformPhoneMaintenance, !useShizukuWiFi else { return }
        log(.info, .system, "正在重启 ADB 守护进程以清理冲突……")
        let path = selectedADBPath
        resetBridgeRetry()
        adbWasAuthorized = false
        adbTransientMissingScans = 0
        nextADBScanAt = 0
        liveBridgeStatus = "正在重启 ADB 并重新扫描已授权设备……"
        Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                _ = ADBInspector.restartADBServer(at: path)
                // Allow adb server and USB device enumeration 1.2 seconds to settle
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }.value
            guard let self else { return }
            self.resetBridgeRetry()
            self.nextADBScanAt = 0
            self.inspectADB()
        }
    }
}
#endif
