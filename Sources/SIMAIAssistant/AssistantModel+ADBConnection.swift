#if os(macOS)
import Foundation
import SIMAICore

/// ADB connection lifecycle, retry scheduling and lightweight bridge health.
@MainActor
extension AssistantModel {
    func setAutoADBDetectionEnabled(_ enabled: Bool) {
        guard canPerformPhoneMaintenance else { return }
        autoADBDetectionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_AUTO_ADB")
        if enabled {
            nextADBScanAt = 0
            autoInspectADBIfNeeded(force: true)
        }
    }

    func autoInspectADBIfNeeded(force: Bool = false) {
        guard !useShizukuWiFi, autoADBDetectionEnabled, !adbChecking, !adbInstalling,
              !liveVoiceStarting, !liveVoiceActive,
              force || ProcessInfo.processInfo.systemUptime >= nextADBScanAt else { return }
        adbChecking = true
        let path = selectedADBPath
        let scanGeneration = adbScanGeneration
        nextADBScanAt = ProcessInfo.processInfo.systemUptime + (bridgeLink == nil ? 2.5 : 12)
        Task { [weak self] in
            let (found, description) = await Task.detached(priority: .userInitiated) {
                let found = ADBInspector.inspect(at: path)
                let description = ADBInspector.discoveryLabel(at: path)
                return (found, description)
            }.value
            guard let self else { return }
            guard scanGeneration == self.adbScanGeneration,
                  path == self.selectedADBPath else { return }
            self.adbChecking = false
            if self.adbStatus != found.status { self.adbStatus = found.status }
            if self.adbDiscoveryDescription != description { self.adbDiscoveryDescription = description }
            let connected = found.authorized == 1
            let hasOfflineDevice = found.offline > 0
            self.nextADBScanAt = ProcessInfo.processInfo.systemUptime + (
                self.bridgeLink == nil ? (hasOfflineDevice ? 1.0 : 2.5) :
                BridgeRetryPolicy.adbScanInterval(
                    authorizedDevices: found.authorized,
                    recentlySynced: self.liveBridgeLastSync.map {
                        Date().timeIntervalSince($0) <= 15
                    } ?? false))
            let signature = "\(found.installed)/\(found.authorized)/\(found.unauthorized)/\(found.offline)/\(description)"
            if signature != self.adbScanSignature {
                self.adbScanSignature = signature
                self.log(connected ? .info : .warn, .system,
                         "自动识别 Android ADB 状态变化",
                         details: ["installed": "\(found.installed)",
                                   "authorized": "\(found.authorized)",
                                   "unauthorized": "\(found.unauthorized)",
                                   "offline": "\(found.offline)",
                                   "source": description])
            }
            if found.offline > 0 && found.authorized == 0 {
                self.reconnectOfflineADBIfNeeded(at: path)
            }
            // One failed adb devices scan commonly happens while the
            // shell/PCM helper is busy. Do NOT treat a single empty scan
            // as a disconnect or tear down an existing forward.
            if connected { self.adbTransientMissingScans = 0 }
            else { self.adbTransientMissingScans += 1 }
            let stableConnected = connected ||
                (self.adbWasAuthorized && self.adbTransientMissingScans < 3)
            self.adbWasAuthorized = stableConnected
            if connected { self.inspectInstalledCompanionVersion(force: false) }
            else if !stableConnected {
                self.companionVersionRequestID = nil
                self.nextCompanionVersionCheck = 0
                if self.installedCompanionVersion != "待连接" { self.installedCompanionVersion = "待连接" }
                if self.companionPermissions != .init() { self.companionPermissions = .init() }
            }
            if stableConnected && self.liveSyncEnabled && self.bridgeLink == nil {
                self.resetBridgeRetry()
                self.pollLiveBridge()
            } else if !stableConnected && self.liveSyncEnabled {
                let status = "ADB 暂时不可用，保留已有连接并自动重试"
                if self.liveBridgeStatus != status { self.liveBridgeStatus = status }
            }
        }
    }

    /// Manual and automatic scans share one reconnect command and cooldown.
    /// Never start an ADB reconnect while a call owns the transport.
    func reconnectOfflineADBIfNeeded(at path: String) {
        guard !useShizukuWiFi, path == selectedADBPath, canPerformPhoneMaintenance,
              !wifiTrustImporting, !webhookSyncBusy, !phoneDiagnosticsCollecting,
              let token = adbOfflineReconnect.begin(now: ProcessInfo.processInfo.systemUptime) else { return }
        let generation = adbScanGeneration
        log(.warn, .system, "检测到离线 ADB 设备，正在自动重连")
        Task { [weak self] in
            let _ = await Task.detached(priority: .utility) {
                ADBInspector.reconnectOffline(at: path)
            }.value
            guard let self else { return }
            self.adbOfflineReconnect.finish(token, now: ProcessInfo.processInfo.systemUptime)
            guard self.adbScanGeneration == generation, self.selectedADBPath == path,
                  !self.useShizukuWiFi else { return }
            // Let the next ordinary scan observe the result immediately.
            self.nextADBScanAt = 0
        }
    }

    func setLiveSyncEnabled(_ value: Bool) {
        guard canPerformPhoneMaintenance else { return }
        liveSyncEnabled = value
        UserDefaults.standard.set(value, forKey: "SIMAI_LIVE_SYNC")
        if value {
            resetBridgeRetry()
            liveBridgeStatus = "正在连接手机"
            pollLiveBridge()
        } else {
            closeLiveBridge()
            wirelessRecovery = WirelessRecovery()
            consecutivePollFailures = 0
            wifiDirectActive = false
            shizukuAudioReady = false
            isShizukuReady = false
            connectionTransport = "DISCONNECTED"
            liveBridgeStatus = "已关闭自动同步"
            livePhoneState = "未连接"
        }
    }

    func closeLiveBridge() {
        verifiedWiFiService = nil
        phoneSIMCards = []
        confirmedSIMSlot = nil
        simRoutingSupported = false
        liveBridgeLastSync = nil
        lastAdvancingPhoneObservation = nil
        companionVersionRequestID = nil
        nextCompanionVersionCheck = 0
        installedCompanionVersion = "待连接"
        companionPermissions = .init()
        lastAndroidAnswerPermission = nil
        if let link = bridgeLink {
            let selected = selectedADBPath
            Task.detached(priority: .utility) {
                ADBInspector.closeBridge(at: selected, link: link)
            }
        }
        bridgeLink = nil
        bridgeBusy = false
        bridgeUsingFileFallback = false
        nextHTTPRecoveryAttempt = 0
        nextBridgeForwardAttempt = 0
        bridgeGeneration += 1
        // Preserve cursor on temporary USB disconnect to avoid replaying old call events.
    }

    func inspectBridgeHealth() {
        guard canPerformPhoneMaintenance, !useShizukuWiFi else { return }
        guard !adbBridgeHealthChecking && !adbInstalling else { return }
        adbBridgeHealthChecking = true
        let adb = selectedADBPath
        let link = bridgeLink
        let generation = bridgeGeneration
        Task { [weak self] in
            let report = await Task.detached(priority: .utility) {
                let report = ADBInspector.inspectBridgeHealth(at: adb, link: link)
                return report
            }.value
            guard let self else { return }
            self.adbBridgeHealthChecking = false
            guard generation == self.bridgeGeneration else { return }
            self.adbTransportHealth = report.transport
            self.adbShellHealth = report.shell
            self.adbForwardHealth = report.forward
            self.adbBridgeHealthDetail = report.reason
            if report.code == "ADB_FORWARD_MISSING", !self.liveVoiceActive, !self.liveVoiceStarting,
               !self.answerCallBusy, self.livePhoneState != "RINGING", self.livePhoneState != "OFFHOOK" {
                self.closeLiveBridge()
                self.resetBridgeRetry()
                self.pollLiveBridge()
            }
            self.log(report.code == "PHONE_SERVICE_TIMEOUT" ? .warn : .info,
                     .call, "已检查 ADB / Shell / 状态端口健康",
                     details: ["diagnosis": report.code,
                               "transport": report.transport,
                               "shell": report.shell,
                               "forward": report.forward])
        }
    }

    func resetBridgeRetry() {
        bridgeRetryAfter = 0
        bridgeConsecutiveFailures = 0
    }

    func schedulePhoneMonitorWakeIfNeeded(reason: String) {
        guard ["SNAPSHOT_INVALID_OR_STALE", "SNAPSHOT_UNAVAILABLE"].contains(reason),
              !useShizukuWiFi, liveSyncEnabled, !adbInstalling,
              ProcessInfo.processInfo.systemUptime >= nextPhoneMonitorWakeAt else { return }
        // Repeated background FGS wake requests can be rejected by vivo.
        // Avoid hammering ADB and triggering more competing adb commands.
        nextPhoneMonitorWakeAt = ProcessInfo.processInfo.systemUptime + 25
        let adb = selectedADBPath
        let generation = bridgeGeneration
        Task { [weak self] in
            let code = await Task.detached(priority: .utility) {
                let code = ADBInspector.wakePhoneMonitorIfDesired(at: adb)
                return code
            }.value
            guard let self, self.liveSyncEnabled, !self.useShizukuWiFi,
                  self.bridgeGeneration == generation, self.selectedADBPath == adb else { return }
            let requested = ["PHONE_MONITOR_WAKE_REQUESTED",
                             "PHONE_MONITOR_ACTIVITY_WAKE_REQUESTED"].contains(code)
            self.log(requested ? .info : .warn,
                     .call, "已检查 Android 电话监听服务自动恢复",
                     details: ["recovery": code])
            if !requested && code != "PHONE_MONITOR_USER_DISABLED" {
                self.nextPhoneMonitorWakeAt = ProcessInfo.processInfo.systemUptime + 60
            }
            if requested {
                // ADB remains authorized. Prefer fresh file snapshots
                // while the phone's HTTP listener is starting.
                self.resetBridgeRetry()
                self.bridgeUsingFileFallback = true
                self.nextHTTPRecoveryAttempt = ProcessInfo.processInfo.systemUptime + 12
                self.pollLiveBridge()
            }
        }
    }

    func noteBridgeFailure(code: String, domain: String) {
        bridgeConsecutiveFailures += 1
        let delay: Int
        if bridgeLink == nil {
            // Fast retry while disconnected so USB plug-in or background wake reconnects quickly
            delay = 2
        } else if consecutivePollFailures < maxPollFailuresBeforeDisconnect {
            delay = 1
        } else {
            delay = min(5, Int(BridgeRetryPolicy.delay(after: bridgeConsecutiveFailures)))
        }
        bridgeRetryAfter = ProcessInfo.processInfo.systemUptime + TimeInterval(delay)
        let isStartup = ProcessInfo.processInfo.systemUptime < startupBridgeGraceUntil &&
            bridgeConsecutiveFailures <= 5
        let status = isStartup
            ? "手机启动同步中 · 正在自动恢复电话监听（无需手动重连）"
            : (consecutivePollFailures < maxPollFailuresBeforeDisconnect
                ? "正在同步手机状态（重试中）"
                : "连接中断，将在约 \(delay) 秒后自动重试")
        if liveBridgeStatus != status { liveBridgeStatus = status }
        // One warning per outage, then sparse checkpoints. Avoid dozens of
        // redundant JSONL entries when the phone's ADB tunnel remains unreachable.
        if bridgeConsecutiveFailures == 1 || bridgeConsecutiveFailures % 8 == 0 {
            log(isStartup ? .info : .warn, .call,
                isStartup ? "ADB 电话状态启动阶段正在重试" : "ADB 电话状态桥接连接中断",
                details: ["errorDomain": domain, "errorCode": code,
                          "retrySeconds": "\(delay)", "failures": "\(bridgeConsecutiveFailures)"])
        }
    }
}
#endif
