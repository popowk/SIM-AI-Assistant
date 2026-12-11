#if os(macOS)
import Foundation
import AppKit
import SwiftUI
import WebKit
import SIMAICore

/// Receive only fixed, anonymous microphone-route codes from the official
/// ChatGPT frame in which capture actually happens. The main frame's JS
/// variables do not reflect getUserMedia called in an embedded frame.
private final class SIMAIMicRouteSignalHandler: NSObject, WKScriptMessageHandler {
    weak var browser: EmbeddedChatGPTVoiceBrowser?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "simaiMicRoute" else { return }
        let origin = message.frameInfo.securityOrigin
        guard origin.protocol == "https",
              origin.host == "chatgpt.com" ||
                origin.host.hasSuffix(".chatgpt.com") else { return }
        guard let code = message.body as? String,
              ["BLACKHOLE2_CAPTURE_VERIFIED", "BLACKHOLE2_TRACK_ENDED",
               "WRONG_CAPTURE_DEVICE", "BLACKHOLE2_NOT_VISIBLE",
               "BLACKHOLE2_CAPTURE_FAILED",
               "BLACKHOLE2_SIGNAL_PRESENT", "BLACKHOLE2_SIGNAL_SILENT",
               "BLACKHOLE2_SIGNAL_METER_UNAVAILABLE",
               "BLACKHOLE2_TRACK_MUTED", "BLACKHOLE2_TRACK_UNMUTED",
               "BLACKHOLE2_RTP_AUDIO_PRESENT", "BLACKHOLE2_RTP_AUDIO_SILENT"].contains(code) else { return }
        let target = browser
        Task { @MainActor [weak self, weak target] in
            guard let target, self?.browser === target else { return }
            target.receiveMicrophoneFrameSignal(code)
        }
    }
}

/// An opt-in, *experimental* browser for the public ChatGPT website.
/// No passwords, cookies, auth tokens, chat messages, speech, or page HTML
/// are read into this app or diagnostics. WebKit owns persistent sign-in.
@MainActor
final class EmbeddedChatGPTVoiceBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var status = "首次使用请在内嵌网页自行登录 ChatGPT"
    @Published private(set) var microphoneActive = false
    @Published private(set) var loaded = false
    @Published private(set) var isolatedAudioOutputEnabled = true
    @Published private(set) var isolatedOutputReady = false
    @Published private(set) var isolatedMicrophoneReady = false
    @Published private(set) var isolatedMicrophoneStatus = "等待确认 ChatGPT 实际录音设备为 BlackHole 2ch"
    @Published private(set) var microphoneSignalStatus = "尚未检测网页虚拟麦克风的实际声音电平"
    @Published private(set) var webRTPSignalStatus = "等待确认 ChatGPT 是否实际向 WebRTC 发送声音"
    var onIsolatedMicrophoneChange: ((Bool) -> Void)?
    private var lastMicrophoneRouteCheck = Date.distantPast
    private var lastVerifiedMicrophoneFrameAt = Date.distantPast
    private var microphoneSignalHandler: SIMAIMicRouteSignalHandler?

    @Published private(set) var playbackBlocked = false
    private var playbackProbeGate = VoicePlaybackProbeGate()
    @Published private(set) var isolatedOutputStatus = "等待 Voice 网页创建独立声音通道"
    var onIsolatedOutputChange: ((Bool) -> Void)?
    private var isolateCheckBusy = false
    private var routeGeneration = 0
    private var lastIsolationCheck = Date.distantPast
    private var microphoneProbeID: UUID?
    private var isolationProbeID: UUID?
    private var lastMicrophoneDiagnostic: String?
    private var lastOutputDiagnostic: String?

    private func invalidateRouteChecks() {
        routeGeneration += 1
        microphoneProbeID = nil
        isolationProbeID = nil
        isolateCheckBusy = false
        lastMicrophoneRouteCheck = .distantPast
        lastIsolationCheck = .distantPast
        playbackProbeGate.reset()
        lastMicrophoneDiagnostic = nil
        lastOutputDiagnostic = nil
        lastVerifiedMicrophoneFrameAt = .distantPast
    }

    func setIsolatedAudioOutputEnabled(_ enabled: Bool) {
        isolatedAudioOutputEnabled = enabled
        if !enabled { updateIsolatedOutputReady(false) }
        else if loaded { routeCurrentVoiceAudioIfNeeded(force: true) }
    }

    /// Called on the main actor from the authenticated WebKit frame where
    /// a genuine BlackHole microphone track was checked. No device ID,
    /// audio samples or page content are sent to the host process.
    func receiveMicrophoneFrameSignal(_ code: String) {
        guard loaded, microphoneActive, isOfficialPage else { return }
        if code == "BLACKHOLE2_TRACK_MUTED" {
            microphoneSignalStatus = "WebKit 实际录音音轨被系统静音，GPT 无法收到此段声音"
            onDiagnostic?(code)
            return
        }
        if code == "BLACKHOLE2_TRACK_UNMUTED" {
            microphoneSignalStatus = "WebKit 录音音轨已解除系统静音，继续检测声音"
            onDiagnostic?(code)
            return
        }
        if code.hasPrefix("BLACKHOLE2_RTP_") {
            let description = code == "BLACKHOLE2_RTP_AUDIO_PRESENT"
                ? "WebRTC 音轨已发送非静音音频（不代表 GPT 已识别）"
                : "WebRTC 输出音轨持续无声，GPT 可能没有收到声音"
            if webRTPSignalStatus != description {
                webRTPSignalStatus = description
                onDiagnostic?(code)
            }
            return
        }
        if code.hasPrefix("BLACKHOLE2_SIGNAL_") {
            let description: String
            switch code {
            case "BLACKHOLE2_SIGNAL_PRESENT":
                description = "网页中的 BlackHole 2ch 麦克风检测到非零声音电平"
            case "BLACKHOLE2_SIGNAL_SILENT":
                description = "网页已选 BlackHole 2ch，但输入音轨连续静音；GPT 可能听不到电话"
            default:
                description = "网页麦克风音量监测不可用；不能确认 GPT 收到了声音"
            }
            if microphoneSignalStatus != description {
                microphoneSignalStatus = description
                onDiagnostic?(code)
            }
            return
        }
        if code == "BLACKHOLE2_CAPTURE_VERIFIED" {
            lastVerifiedMicrophoneFrameAt = Date()
            let description = "已核对 ChatGPT Voice 的实际输入为 BlackHole 2ch（网页音轨）"
            if isolatedMicrophoneStatus != description { isolatedMicrophoneStatus = description }
            updateIsolatedMicrophoneReady(true)
        } else {
            lastVerifiedMicrophoneFrameAt = .distantPast
            microphoneSignalStatus = "虚拟麦克风音轨已停止，声音电平待重新检测"
            isolatedMicrophoneStatus = code == "BLACKHOLE2_TRACK_ENDED"
                ? "ChatGPT 虚拟麦克风音轨已结束，等待重新建立"
                : "GPT 麦克风音轨不符合 BlackHole 2ch，已拒绝自动接听"
            updateIsolatedMicrophoneReady(false)
            onDiagnostic?(code)
        }
    }

    private func updateIsolatedMicrophoneReady(_ ready: Bool) {
        guard isolatedMicrophoneReady != ready else { return }
        isolatedMicrophoneReady = ready
        onIsolatedMicrophoneChange?(ready)
    }

    private func updateIsolatedOutputReady(_ ready: Bool) {
        guard isolatedOutputReady != ready else { return }
        isolatedOutputReady = ready
        onIsolatedOutputChange?(ready)
    }
    @Published var automaticVoiceButtonEnabled =
        UserDefaults.standard.object(forKey: "SIMAI_EMBEDDED_VOICE_AUTOCLICK") as? Bool ?? true
    @Published var destinationDraft =
        UserDefaults.standard.string(forKey: "SIMAI_CHATGPT_FIXED_URL") ?? ChatGPTDestination.home
    @Published private(set) var rememberMicrophoneApproval =
        UserDefaults.standard.object(forKey: "SIMAI_REMEMBER_CHATGPT_MIC") as? Bool ?? true
    private let micApprovalKey = "SIMAI_CHATGPT_MIC_PREVIOUSLY_APPROVED"
    // Unlike the previous "remember after successful capture" option,
    // this explicit site-level choice is always visible in BOTH windows.
    @Published private(set) var alwaysAllowOfficialMicrophone =
        UserDefaults.standard.bool(forKey: "SIMAI_CHATGPT_MIC_ALWAYS_ALLOW")

    func setAlwaysAllowOfficialMicrophone(_ allowed: Bool) {
        alwaysAllowOfficialMicrophone = allowed
        UserDefaults.standard.set(allowed, forKey: "SIMAI_CHATGPT_MIC_ALWAYS_ALLOW")
        // Off always means ASK, even when an older release remembered success.
        status = allowed
            ? "本站麦克风已设为始终允许（仅 chatgpt.com）；macOS 系统权限仍生效"
            : "本站麦克风已改为每次询问；不会再自动授权网页"
        onDiagnostic?(allowed ? "VOICE_SITE_MIC_ALWAYS_ALLOWED" : "VOICE_SITE_MIC_ASK_EACH_TIME")
    }

    var configuredURL: URL {
        ChatGPTDestination.validated(
            UserDefaults.standard.string(forKey: "SIMAI_CHATGPT_FIXED_URL") ?? ""
        ) ?? URL(string: ChatGPTDestination.home)!
    }

    /// Saving is limited to official HTTPS ChatGPT pages. No content, tokens
    /// or conversation text are inspected or included in diagnostics.
    @discardableResult
    func saveDestination() -> Bool {
        guard let selected = ChatGPTDestination.validated(destinationDraft) else {
            status = "网址不合规：仅支持 chatgpt.com 的 HTTPS 页面，不允许账号信息或查询参数"
            return false
        }
        let previous = configuredURL
        UserDefaults.standard.set(selected.absoluteString, forKey: "SIMAI_CHATGPT_FIXED_URL")
        destinationDraft = selected.absoluteString
        if loaded && !microphoneActive && previous != selected {
            webView.load(URLRequest(url: selected))
            status = "已保存固定网址并重新打开指定 ChatGPT 页面"
        } else {
            status = microphoneActive
                ? "固定网址已保存；当前 Voice 不受影响，下次打开自动使用"
                : "固定网址已保存；后续来电自动从这个地址启动"
        }
        return true
    }

    func setRememberMicrophoneApproval(_ enabled: Bool) {
        rememberMicrophoneApproval = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_REMEMBER_CHATGPT_MIC")
        if !enabled {
            UserDefaults.standard.removeObject(forKey: micApprovalKey)
            status = "不再记住网站麦克风许可；下次使用会重新请求确认"
        } else {
            status = "已开启许可记忆；在网页首次同意麦克风后才自动记住"
        }
    }

    // Merely constructing WKWebView can allocate WebKit processes. Keep
    // the whole web view lazy until an incoming call or manual sign-in.
    private var storedWebView: WKWebView?
    var webView: WKWebView {
        if let storedWebView { return storedWebView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let handler = SIMAIMicRouteSignalHandler()
        handler.browser = self
        microphoneSignalHandler = handler
        configuration.userContentController.add(handler, name: "simaiMicRoute")

        // Media autoplay is not equivalent to microphone permission.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // Route only this WKWebView's audio elements, NOT the whole Mac.
        // When a target sink is known, postpone HTMLMediaElement.play()
        // until the device has been selected. Failure does not fall back
        // to system output, protecting unrelated movie audio.
        let isolatedMediaScript = ChatGPTVoiceScripts.isolatedMedia
        configuration.userContentController.addUserScript(WKUserScript(
            source: isolatedMediaScript, injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        storedWebView = view
        return view
    }
    var onMicrophoneChange: ((Bool) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    private var lastStartAttempt = Date.distantPast
    private var previousCaptureState: WKMediaCaptureState = .none

    /// Muting the mic is not the same as ending Voice. In particular,
    /// WKWebView can report .muted while the Voice session is still alive.
    var voiceSessionActuallyEnded: Bool {
        loaded && webView.microphoneCaptureState == .none
    }

    private var isOfficialPage: Bool {
        let url = storedWebView?.url
        return url?.scheme?.lowercased() == "https" &&
            url?.host?.lowercased() == "chatgpt.com"
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        let url = configuredURL
        loaded = true
        webView.load(URLRequest(url: url,
                                cachePolicy: .useProtocolCachePolicy))
        status = "正在载入已保存的 ChatGPT 页面；首次使用请自行登录"
    }

    func restartVoiceForRecovery() {
        guard loaded, isOfficialPage else { return }
        invalidateRouteChecks()
        lastStartAttempt = .distantPast
        updateIsolatedOutputReady(false)
        updateIsolatedMicrophoneReady(false)
        webView.reload()
    }

    func reload() {
        if loaded { webView.reload() }
        else { loadIfNeeded() }
    }

    /// A failed or finished PSTN call must NEVER navigate the visible
    /// ChatGPT browser to blank HTML. Keep the website, Voice controls,
    /// microphone permission and logged-in WebKit data in place for review
    /// and for a subsequent call. Only an explicit user disable or app exit
    /// may release the page.
    func preservePageAfterCall(reason: String) {
        guard loaded else { return }
        status = reason == "TIMEOUT"
            ? "本次来电 Voice 准备超时：未接听，ChatGPT 页面保留，可继续检查 Voice"
            : "本次来电已结束，ChatGPT 页面已保留；不自动刷新或清空"
        onDiagnostic?(reason == "TIMEOUT"
                      ? "VOICE_START_TIMEOUT_PAGE_PRESERVED"
                      : "VOICE_CALL_ENDED_PAGE_PRESERVED")
    }

    /// Unload the official web application between calls to release page,
    /// WebRTC and JavaScript resources. Persistent WebKit sign-in is kept;
    /// WebKit may retain shared process memory until macOS reclaims it.
    func releaseForIdle() {
        guard loaded else { return }
        loaded = false
        invalidateRouteChecks()
        lastStartAttempt = .distantPast
        updateIsolatedMicrophoneReady(false)
        playbackBlocked = false
        microphoneSignalStatus = "尚未检测网页虚拟麦克风的实际声音电平"
        webRTPSignalStatus = "等待确认 ChatGPT 是否实际向 WebRTC 发送声音"
        isolateCheckBusy = false
        updateIsolatedOutputReady(false)
        webView.stopLoading()
        previousCaptureState = .none
        webView.loadHTMLString("", baseURL: nil)
        if microphoneActive {
            microphoneActive = false
            onMicrophoneChange?(false)
        }
        status = "空闲省内存：ChatGPT 网页已卸载，登录数据保留"
        onDiagnostic?("VOICE_PAGE_UNLOADED_IDLE")
    }

    /// Called only after the owning window has been detached. Do not use
    /// this for ordinary call completion: keep the warm page between calls.
    func discardWebView() {
        releaseForIdle()
        guard let view = storedWebView else { return }
        invalidateRouteChecks()
        microphoneSignalHandler?.browser = nil
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "simaiMicRoute")
        view.stopLoading()
        view.removeFromSuperview()
        storedWebView = nil
        microphoneSignalHandler = nil
    }

    func resetStartAttemptThrottle() {
        lastStartAttempt = .distantPast
    }

    /// Stops the active Voice UI in the official ChatGPT page while preserving
    /// the loaded page DOM, WebKit process, and login state for subsequent calls.
    func stopVoiceSessionIfActive() {
        guard loaded && isOfficialPage else { return }
        lastStartAttempt = .distantPast
        let script = """
        (() => {
          if (location.protocol !== 'https:' || location.hostname !== 'chatgpt.com') return;
          const options = Array.from(document.querySelectorAll('button,[role="button"]'));
          for (const el of options) {
            const label = [
              el.getAttribute('aria-label') || '',
              el.getAttribute('title') || '',
              el.getAttribute('data-testid') || '',
              (el.textContent || '').trim().slice(0, 70)
            ].join(' ').trim();
            if (/end|stop|leave|close|hang up|结束|停止|关闭|挂断/i.test(label)) {
              el.click();
              return 'VOICE_STOP_CLICKED';
            }
          }
          return 'NO_STOP_BUTTON';
        })()
        """
        let generation = routeGeneration
        webView.evaluateJavaScript(script) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.loaded, self.routeGeneration == generation else { return }
                self.checkMicrophoneCapture()
            }
        }
    }

    func setAutomaticVoiceButton(_ enabled: Bool) {
        automaticVoiceButtonEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "SIMAI_EMBEDDED_VOICE_AUTOCLICK")
        if enabled {
            status = "实验性自动启动已开启；仅在 ChatGPT 官方网页尝试 Voice 按钮"
        } else {
            status = "网页自动点击已关闭；可在内嵌窗口手动启动 Voice"
        }
    }

    func checkMicrophoneCapture() {
        guard loaded else { return }
        let captureState = webView.microphoneCaptureState
        let active = captureState == .active
        guard captureState != previousCaptureState ||
              active != microphoneActive else { return }
        previousCaptureState = captureState
        microphoneActive = active
        if active && isOfficialPage && rememberMicrophoneApproval {
            // Save only after WebKit confirms a real active capture resulting
            // from the site's permission flow; never pre-grant on first use.
            UserDefaults.standard.set(true, forKey: micApprovalKey)
        }
        status = active
            ? "WebKit 已确认 ChatGPT 正在采集麦克风"
            : captureState == .muted
                ? "Voice 麦克风已静音，语音会话不等于结束"
                : "Voice 已停止使用麦克风；正在判断是否应同步挂断电话"
        onDiagnostic?(active ? "VOICE_WEBKIT_CAPTURE_ACTIVE" : "VOICE_WEBKIT_CAPTURE_INACTIVE")
        if active {
            checkActualMicrophoneRouting(force: true)
        } else if captureState == .none {
            invalidateRouteChecks()
            updateIsolatedMicrophoneReady(false)
        }
        if active && isolatedAudioOutputEnabled {
            routeCurrentVoiceAudioIfNeeded(force: true)
        } else if captureState == .none {
            updateIsolatedOutputReady(false)
        }
        onMicrophoneChange?(active)
    }

    /// Verify which microphone ChatGPT really received, rather than using
    /// WKWebView's generic microphone-capture indicator as proof. No audio,
    /// device IDs, account contents or transcripts ever leave the webpage.
    func checkActualMicrophoneRouting(force: Bool = false) {
        guard loaded, isOfficialPage, microphoneActive,
              force || Date().timeIntervalSince(lastMicrophoneRouteCheck) >= 2 else { return }
        if microphoneProbeID != nil {
            guard Date().timeIntervalSince(lastMicrophoneRouteCheck) >= 8 else { return }
            // A stalled WebKit evaluation must not permanently block later
            // checks. Ignore its eventual completion by request identity.
            updateIsolatedMicrophoneReady(false)
        }
        lastMicrophoneRouteCheck = Date()
        let probe = UUID()
        microphoneProbeID = probe
        let generation = routeGeneration
        let script = #"""
        (() => {
          const code = window.__simaiMicRouteCode || 'MIC_HOOK_MISSING';
          const tracks = [...(window.__simaiMicTracks || [])];
          const live = tracks.some(t => t.readyState === 'live');
          return code === 'BLACKHOLE2_CAPTURE_VERIFIED' && live
            ? 'BLACKHOLE2_CAPTURE_VERIFIED' : live ? 'MIC_NOT_VERIFIED' : code;
        })()
        """#
        webView.evaluateJavaScript(script) { [weak self] value, error in
            Task { @MainActor [weak self] in
                guard let self, self.loaded, self.routeGeneration == generation,
                      self.microphoneProbeID == probe else { return }
                self.microphoneProbeID = nil
                guard self.microphoneActive else { return }
                let code = error == nil ? (value as? String ?? "MIC_CHECK_FAILED")
                                        : "MIC_CHECK_FAILED"
                let frameAge: TimeInterval? =
                    self.lastVerifiedMicrophoneFrameAt == .distantPast ? nil
                    : Date().timeIntervalSince(self.lastVerifiedMicrophoneFrameAt)
                let frameFresh = frameAge.map { $0 >= 0 && $0 < 8 } ?? false
                let verified = VoiceMicrophoneRoutePolicy.verified(
                    mainFrameCode: code, childFrameLastSignalAge: frameAge
                )
                self.updateIsolatedMicrophoneReady(verified)
                if frameFresh && code != "BLACKHOLE2_CAPTURE_VERIFIED" {
                    let description = "BlackHole 2ch 实际采集已由 Voice 子页面验证"
                    if self.isolatedMicrophoneStatus != description { self.isolatedMicrophoneStatus = description }
                    return
                }
                let message: [String: String] = [
                    "BLACKHOLE2_CAPTURE_VERIFIED": "ChatGPT 正在使用 BlackHole 2ch 采集电话声音",
                    "WAITING_FOR_CAPTURE": "等待 ChatGPT 网页开始录音",
                    "BLACKHOLE2_CHECKING": "正在确认 ChatGPT 输入设备",
                    "BLACKHOLE2_NOT_VISIBLE": "网页未识别 BlackHole 2ch；不能确认 GPT 能听到电话",
                    "WRONG_CAPTURE_DEVICE": "网页选中了错误麦克风，已停止该音轨以防混入环境声音",
                    "BLACKHOLE2_CAPTURE_FAILED": "BlackHole 2ch 录音请求失败",
                    "VOICE_CAPTURE_UNSUPPORTED": "网页不支持受控麦克风采集",
                    "MIC_HOOK_MISSING": "网页麦克风隔离尚未安装",
                ]
                let description = message[code] ?? "麦克风未通过验证（\(code)）"
                if self.isolatedMicrophoneStatus != description { self.isolatedMicrophoneStatus = description }
                if self.lastMicrophoneDiagnostic != code {
                    self.lastMicrophoneDiagnostic = code
                    self.onDiagnostic?(code)
                }
            }
        }
    }

    /// Best effort per-page speaker selection supported by macOS WebKit.
    /// This inspects ONLY audio device labels and active media elements; it
    /// does not read ChatGPT text, cookies, microphone samples or WebRTC data.
    /// We never claim a working route based only on an available API.
    func routeCurrentVoiceAudioIfNeeded(force: Bool = false) {
        guard loaded, isolatedAudioOutputEnabled, isOfficialPage,
              microphoneActive,
              force || Date().timeIntervalSince(lastIsolationCheck) >= 2 else { return }
        if isolateCheckBusy {
            guard Date().timeIntervalSince(lastIsolationCheck) >= 8 else { return }
            updateIsolatedOutputReady(false)
        }
        isolateCheckBusy = true
        lastIsolationCheck = Date()
        let probe = UUID()
        isolationProbeID = probe
        let generation = routeGeneration
        let functionBody = #"""
        if (location.protocol !== 'https:' || location.hostname !== 'chatgpt.com') {
          return {code:'ORIGIN_NOT_ALLOWED'};
        }
        if (!navigator.mediaDevices || !navigator.mediaDevices.enumerateDevices) {
          return {code:'MEDIA_DEVICES_UNAVAILABLE'};
        }
        if (typeof HTMLMediaElement.prototype.setSinkId !== 'function') {
          return {code:'SET_SINK_UNSUPPORTED'};
        }
        let devices;
        try { devices = await navigator.mediaDevices.enumerateDevices(); }
        catch (_) { return {code:'ENUMERATE_OUTPUT_FAILED'}; }
        const target = devices.find(d => d.kind === 'audiooutput'
          && (d.label || '').toLowerCase().includes('blackhole 16ch'));
        if (!target || !target.deviceId) {
          return {code:'BLACKHOLE16_NOT_LISTED'};
        }
        // Includes detached Audio() objects which registered at play().
        window.__simaiAudioSinkID = target.deviceId;
        const set = new Set([
          ...document.querySelectorAll('audio, video'),
          ...(window.__simaiAudioElements || [])
        ]);
        let count = 0, unsupported = 0, failed = 0;
        for (const node of set) {
          if (!(node instanceof HTMLMediaElement)) continue;
          if (typeof node.setSinkId !== 'function') { unsupported++; continue; }
          try {
            await node.setSinkId(target.deviceId);
            if (node.sinkId === target.deviceId) count++;
          } catch (_) { failed++; }
        }
        for (const ctx of (window.__simaiAudioContexts || [])) {
          if (ctx.state === 'closed') {
            window.__simaiAudioContexts.delete(ctx);
            continue;
          }
          if (typeof ctx.setSinkId === 'function') {
            try {
              await ctx.setSinkId(target.deviceId);
              if (ctx.sinkId === target.deviceId) count++;
            } catch (_) { failed++; }
          }
        }
        // Enumerating BlackHole alone is not verification. At least one
        // actual media element/context must confirm its sink selection.
        if (count > 0 && failed === 0 && unsupported === 0) {
          return {code:'ISOLATED_WEB_MEDIA_ROUTED'};
        }
        if (failed || unsupported) return {code:'OUTPUT_SELECTION_REJECTED'};
        return {code:'VOICE_REMOTE_MEDIA_NOT_READY'};
        """#
        webView.callAsyncJavaScript(functionBody, arguments: [:], in: nil,
                                    in: .page) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.routeGeneration == generation,
                      self.isolationProbeID == probe else { return }
                self.isolationProbeID = nil
                self.isolateCheckBusy = false
                guard self.loaded && self.isolatedAudioOutputEnabled && self.microphoneActive else { return }
                let code: String
                switch result {
                case .success(let value):
                    code = (value as? [String: Any])?["code"] as? String ??
                        "ISOLATED_OUTPUT_UNKNOWN"
                case .failure:
                    code = "ISOLATED_OUTPUT_SCRIPT_UNSUPPORTED"
                }
                let ready = code == "ISOLATED_WEB_MEDIA_ROUTED"
                self.updateIsolatedOutputReady(ready)
                if ready {
                    let description = "GPT 网页音频独立输出至 BlackHole 16ch；系统视频不切换"
                    if self.isolatedOutputStatus != description { self.isolatedOutputStatus = description }
                } else {
                    let descriptions: [String: String] = [
                        "BLACKHOLE16_NOT_LISTED": "网页未列出 BlackHole 16ch；请确认已安装并授予麦克风权限",
                        "SET_SINK_UNSUPPORTED": "WebKit 不支持该页面的单独输出选择",
                        "VOICE_REMOTE_MEDIA_NOT_READY": "等待 Voice 网页创建可独立路由的声音流",
                        "OUTPUT_SELECTION_REJECTED": "ChatGPT 网页拒绝单独输出；不会改变系统扬声器或自动接听",
                        "ISOLATED_OUTPUT_SCRIPT_UNSUPPORTED": "网页独立音频路由检查失败",
                    ]
                    let description = descriptions[code] ?? "独立 GPT 输出未就绪（" + code + "）"
                    if self.isolatedOutputStatus != description { self.isolatedOutputStatus = description }
                }
                // Only a finite list of fixed diagnostics; never include
                // device IDs, media URLs, transcripts or website content.
                if self.lastOutputDiagnostic != code {
                    self.lastOutputDiagnostic = code
                    self.onDiagnostic?(code)
                }
            }
        }
    }

    /// Report the official webpage's media NotAllowedError without reading
    /// page text or trying to forge a trusted browser gesture.
    private func checkPlaybackPermission() {
        guard loaded, isOfficialPage,
              let probe = playbackProbeGate.begin(now: ProcessInfo.processInfo.systemUptime) else { return }
        let generation = routeGeneration
        webView.evaluateJavaScript("Boolean(window.__simaiAutoplayBlocked)") {
            [weak self] value, error in
            Task { @MainActor [weak self] in
                guard let self, self.loaded, self.routeGeneration == generation,
                      self.playbackProbeGate.complete(probe) else { return }
                guard error == nil, let blocked = value as? Bool,
                      blocked != self.playbackBlocked else { return }
                self.playbackBlocked = blocked
                if blocked {
                    self.status = "网页播放受阻：请在 ChatGPT 页面上点击一次继续播放。此问题不是麦克风权限。"
                    self.onDiagnostic?("VOICE_MEDIA_AUTOPLAY_NOT_ALLOWED")
                } else {
                    self.onDiagnostic?("VOICE_MEDIA_PLAYBACK_INTERACTION_RECEIVED")
                }
            }
        }
    }

    /// Called by the existing once-per-2s app health loop. Avoid frequent
    /// DOM activity, and only try while the user opted into experimentation.
    func healthCheck(prepareAudio: () -> Bool) {
        guard loaded else { return }
        checkMicrophoneCapture()
        checkActualMicrophoneRouting()
        checkPlaybackPermission()
        if isolatedAudioOutputEnabled { routeCurrentVoiceAudioIfNeeded() }
        guard automaticVoiceButtonEnabled && isOfficialPage &&
              !playbackBlocked && !microphoneActive &&
              Date().timeIntervalSince(lastStartAttempt) > 10 else { return }
        guard prepareAudio() else {
            status = "BlackHole 2ch／16ch 未准备好；未点击 Voice"
            return
        }
        attemptVoiceStart()
    }

    /// Only clicks a *visible* Voice-start control on the official origin.
    /// No hidden API, credential access, token reuse, authentication bypass,
    /// CAPTCHA interaction, transcription extraction, or login automation.
    /// The web app can change its UI or reject programmatic media gestures.
    func attemptVoiceStart() {
        loadIfNeeded()
        guard isOfficialPage else {
            status = "请先完成 ChatGPT 登录；当前不是 chatgpt.com 页面"
            return
        }
        guard !microphoneActive else { return }
        lastStartAttempt = Date()
        let script = """
        (() => {
          if (location.protocol !== 'https:' || location.hostname !== 'chatgpt.com')
            return 'VOICE_ORIGIN_BLOCKED';
          const options = Array.from(document.querySelectorAll('button,[role="button"]'));
          for (const el of options) {
            const label = [
              el.getAttribute('aria-label') || '',
              el.getAttribute('title') || '',
              el.getAttribute('data-testid') || '',
              (el.textContent || '').trim().slice(0, 70)
            ].join(' ').trim();
            if (!label) continue;
            if (/end|stop|leave|mute|close|hang up|结束|停止|关闭|静音|挂断/i.test(label))
              continue;
            const likelyStart = /(^|\\s)(start voice|use voice|voice mode|voice chat|语音模式|开始语音|语音对话)(\\s|$)/i.test(label);
            const exactVoice = /^(voice|语音)$/i.test(label);
            const testId = el.getAttribute('data-testid') || '';
            const knownButton = /voice[-_](mode|start|button)/i.test(testId);
            if (!likelyStart && !exactVoice && !knownButton)
              continue;
            if (el.disabled || el.getAttribute('aria-disabled') === 'true')
              continue;
            const r = el.getBoundingClientRect();
            if (!r.width || !r.height) continue;
            el.click();
            return 'VOICE_BUTTON_CLICK_ATTEMPTED';
          }
          return 'VOICE_BUTTON_NOT_FOUND';
        })()
        """
        let generation = routeGeneration
        webView.evaluateJavaScript(script) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.loaded, self.routeGeneration == generation else { return }
                if error != nil {
                    self.status = "网页拒绝实验性 Voice 点击；请在窗口中手动启动"
                    self.onDiagnostic?("VOICE_SCRIPT_REJECTED")
                } else if let result = result as? String, result == "VOICE_BUTTON_CLICK_ATTEMPTED" {
                    self.status = "已尝试点击官方 Voice 按钮；正在等待网页麦克风真正激活"
                    self.onDiagnostic?("VOICE_BUTTON_CLICK_ATTEMPTED")
                } else {
                    self.status = "网页未找到兼容的 Voice 启动按钮；请手动点击，可能是网站已更新"
                    self.onDiagnostic?("VOICE_BUTTON_NOT_FOUND")
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // Helps distinguish an actual ChatGPT navigation from a programmatic
        // release/timeout. Do not log URLs, cookies, or page content.
        guard webView === storedWebView, loaded else { return }
        invalidateRouteChecks()
        updateIsolatedOutputReady(false)
        updateIsolatedMicrophoneReady(false)
        onDiagnostic?("VOICE_WEBVIEW_NAVIGATION_STARTED")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit can crash/restart separately from the SIM AI process.
        // Never silently navigate away during an active cellular call.
        guard webView === storedWebView, loaded else { return }
        invalidateRouteChecks()
        updateIsolatedOutputReady(false)
        updateIsolatedMicrophoneReady(false)
        status = "ChatGPT 网页进程已停止；请重新加载，程序不会在通话中擅自清空页面"
        onDiagnostic?("VOICE_WEB_CONTENT_PROCESS_TERMINATED")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === storedWebView, loaded else { return }
        updateIsolatedOutputReady(false)
        // Subframe navigations may complete after Voice has already started;
        // do not discard another frame's recent verified microphone track.
        if Date().timeIntervalSince(lastVerifiedMicrophoneFrameAt) > 8 {
            updateIsolatedMicrophoneReady(false)
        }
        lastIsolationCheck = .distantPast
        status = isOfficialPage
            ? "ChatGPT 页面已加载；可以在这里登录或开启 Voice"
            : "正在完成网页登录；部分 Google／SSO 方式不支持内嵌浏览器"
        checkMicrophoneCapture()
        // The next 2s health tick may attempt startup, but only after
        // a real owner has enabled the experimental auto-click setting.
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        guard webView === storedWebView, loaded, (error as NSError).code != NSURLErrorCancelled else { return }
        status = "内嵌网页加载失败；请检查网络，或改用外部浏览器"
        onDiagnostic?("VOICE_WEBVIEW_LOAD_FAILED")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard webView === storedWebView, loaded, (error as NSError).code != NSURLErrorCancelled else { return }
        status = "登录或网页连接失败；嵌入式登录可能受到安全限制"
        onDiagnostic?("VOICE_WEBVIEW_NAVIGATION_FAILED")
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === storedWebView, let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // This application deliberately has no editable URL bar. Never let
        // an unrelated website mimic ChatGPT's sign-in page within the app.
        // Preserve OpenAI-controlled authentication redirects; third-party
        // login providers and external links use the user's real browser.
        if url.scheme?.lowercased() == "about" {
            decisionHandler(.allow)
            return
        }
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        let approved = host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") ||
                       host == "openai.com" || host.hasSuffix(".openai.com")
        if approved {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            NSWorkspace.shared.open(url)
            status = "第三方网站已在系统浏览器打开；外部登录会话无法自动回写到 WebKit"
            onDiagnostic?("VOICE_EXTERNAL_ORIGIN_OPENED")
        }
    }

    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        guard webView === storedWebView, loaded else {
            decisionHandler(.deny)
            return
        }
        // The user must authorize capture in the WebKit/macOS permission
        // prompt. Never automatically grant microphone to an auth provider.
        if origin.protocol == "https" && origin.host == "chatgpt.com" &&
           type == .microphone {
            // Explicitly user-configured website permission, analogous to a
            // browser's "Always allow microphone" setting. macOS TCC consent
            // still applies and can be revoked in System Settings.
            if alwaysAllowOfficialMicrophone {
                decisionHandler(.grant)
                onDiagnostic?("VOICE_SITE_MIC_GRANT")
            } else {
                decisionHandler(.prompt)
                onDiagnostic?("VOICE_MIC_PERMISSION_PROMPT")
            }
        } else {
            // Never silently authorize camera capture or third-party hosts.
            decisionHandler(.deny)
            onDiagnostic?("VOICE_MEDIA_PERMISSION_RESTRICTED")
        }
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView === storedWebView, loaded else { return nil }
        // An external authentication popup must remain in a trusted browser;
        // don't copy credentials or OAuth cookies from Safari back into WebKit.
        if let url = navigationAction.request.url, url.scheme == "https" {
            NSWorkspace.shared.open(url)
            status = "已在系统浏览器打开登录跳转；如无法返回内嵌网页，请使用邮箱登录或外部网页"
        }
        return nil
    }
}

#endif
