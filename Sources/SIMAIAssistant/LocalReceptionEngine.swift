#if os(macOS)
import Foundation
import AVFoundation
import Darwin
import SIMAICore

/// Owns one persistent, completely offline recognizer and pre-rendered,
/// fixed system-voice replies. The phone audio stays in bounded RAM buffers.
/// Only fixed status codes go to diagnostic logs. Transcripts are in-memory UI.
final class LocalReceptionEngine {
    enum Event {
        case ready, status(String), heard(String), failed(String)
        case replyTiming(lastAudibleToEndpointMs: Int?, endpointToSocketMs: Int)
        case phrasePreparation(milliseconds: Int)
    }
    private let gate = NSLock()
    private let writeQueue = DispatchQueue(label: "simai.local.asr.write")
    private let prepareQueue = DispatchQueue(label: "simai.local.prepare", qos: .userInitiated)
    private let onEvent: (Event) -> Void
    private let customPhrases: [LocalReceptionPolicy.Reply: String]
    private let simPhrases: [Int: [LocalReceptionPolicy.Reply: String]]
    private var activePhrases: [LocalReceptionPolicy.Reply: String] = [:]
    private var defaultPCM: [LocalReceptionPolicy.Reply: [UInt8]] = [:]
    private var simPCM: [Int: [LocalReceptionPolicy.Reply: [UInt8]]] = [:]
    private var process: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var outputBytes = Data()
    private var disposed = false
    private var preparationStarted = false
    private var ready = false
    private var active = false
    private var generation = 0
    private var pending = 0
    private var replyPCM: [LocalReceptionPolicy.Reply: [UInt8]] = [:]
    private var speaking: [UInt8] = []
    private var transportSuspended = false
    private var cursor = 0
    private var quietUntil = Date.distantPast
    private var policy = LocalReceptionPolicy()
    private var ignoreAfterGoodbye = false
    private var capture: LocalCallCapture?
    private var transcriptOnly = false
    private var lastAudibleCaller: TimeInterval?
    private var replyEndpoint: TimeInterval?
    private var replyLastAudible: TimeInterval?
    /// Promote the same call's recognizer without resetting its capture authorization.
    func promoteToLocalReception() -> Bool {
        gate.lock()
        guard active, ready, !disposed, transcriptOnly,
              let greeting = replyPCM[.greeting], !greeting.isEmpty else { gate.unlock(); return false }
        transcriptOnly = false
        policy = LocalReceptionPolicy(); ignoreAfterGoodbye = false
        speaking = greeting; cursor = 0; quietUntil = .distantPast
        gate.unlock()
        onEvent(.status("GPT 音频不可用，已由本地接待接管"))
        return true
    }
    init(customPhrases: [LocalReceptionPolicy.Reply: String] = [:], simPhrases: [Int: [LocalReceptionPolicy.Reply: String]] = [:], onEvent: @escaping (Event) -> Void) {
        self.customPhrases = customPhrases
        self.simPhrases = simPhrases
        self.onEvent = onEvent
    }
    var isReady: Bool { gate.lock(); defer { gate.unlock() }; return ready && !disposed }
    func canReuse(phrases: [LocalReceptionPolicy.Reply: String], variants: [Int: [LocalReceptionPolicy.Reply: String]] = [:]) -> Bool {
        gate.lock(); defer { gate.unlock() }
        return !disposed && customPhrases == phrases && simPhrases == variants && (preparationStarted || ready)
    }

    /// Select a pre-rendered bank only while no call owns the recognizer.
    func selectSpeech(slot: Int?) -> Bool {
        gate.lock(); defer { gate.unlock() }
        guard ready, !disposed, !active else { return false }
        if let slot, let custom = simPhrases[slot] {
            guard let bank = simPCM[slot] else { return false }
            activePhrases = custom
            replyPCM = bank
        } else {
            activePhrases = customPhrases
            replyPCM = defaultPCM
        }
        return true
    }

    private var isDisposed: Bool {
        gate.lock(); defer { gate.unlock() }; return disposed
    }

    func prepare() {
        gate.lock()
        guard !disposed, !preparationStarted else { gate.unlock(); return }
        preparationStarted = true
        gate.unlock()
        prepareQueue.async { [weak self] in self?.load() }
    }
    private func load() {
        guard !isDisposed else { return }
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("LocalReception"),
              FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("simai-local-asr").path) else {
            fail("LOCAL_ASR_NOT_BUNDLED"); return
        }
        guard LocalModelStore.validate() else { fail("LOCAL_MODEL_MISSING_OR_INVALID"); return }
        guard !isDisposed else { return }
        onEvent(.status("正在准备系统中文语音及本地识别模型…"))
        let preparationStarted = ProcessInfo.processInfo.systemUptime
        var rendered: [LocalReceptionPolicy.Reply: [UInt8]] = [:]
        for phrase in LocalReceptionPolicy.Reply.allCases {
            gate.lock(); let canceled = disposed; gate.unlock()
            if canceled { return }
            let text = customPhrases[phrase]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let bytes = Self.renderFixedPhrase(text.isEmpty ? phrase.text : String(text.prefix(100)),
                                                     canceled: { self.isDisposed }) else {
                if !isDisposed { fail("LOCAL_CHINESE_VOICE_UNAVAILABLE") }
                return
            }
            rendered[phrase] = bytes
        }
        var variants: [Int: [LocalReceptionPolicy.Reply: [UInt8]]] = [:]
        for (slot, phrases) in simPhrases {
            var bank = rendered
            for phrase in LocalReceptionPolicy.Reply.allCases where phrases[phrase] != customPhrases[phrase] {
                guard !isDisposed else { return }
                let text = phrases[phrase] ?? phrase.text
                guard let bytes = Self.renderFixedPhrase(text, canceled: { self.isDisposed }) else {
                    if !isDisposed { fail("LOCAL_CHINESE_VOICE_UNAVAILABLE") }
                    return
                }
                bank[phrase] = bytes
            }
            variants[slot] = bank
        }
        guard !isDisposed else { return }
        if let elapsed = CallQualityDiagnostics.milliseconds(from: preparationStarted,
                to: ProcessInfo.processInfo.systemUptime) {
            onEvent(.phrasePreparation(milliseconds: elapsed))
        }
        let child = Process(), stdin = Pipe(), stdout = Pipe()
        child.executableURL = root.appendingPathComponent("simai-local-asr")
        child.arguments = [LocalModelStore.directory.path]
        child.standardInput = stdin; child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        // Do not let a dead helper send SIGPIPE to the host app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        child.terminationHandler = { [weak self] _ in self?.fail("LOCAL_ASR_EXITED") }
        gate.lock()
        guard !disposed else { gate.unlock(); return }
        defaultPCM = rendered; simPCM = variants; replyPCM = rendered; activePhrases = customPhrases
        process = child; input = stdin; output = stdout
        gate.unlock()
        do { try child.run() }
        catch { fail("LOCAL_ASR_LAUNCH_FAILED"); return }
        gate.lock(); let canceled = disposed; gate.unlock()
        if canceled { if child.isRunning { child.terminate() }; return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, !self.isReady else { return }
            self.fail("LOCAL_ASR_READY_TIMEOUT")
        }
    }
    private func consume(_ data: Data) {
        gate.lock()
        guard !disposed else { gate.unlock(); return }
        outputBytes.append(data)
        if outputBytes.count > 65536 { outputBytes.removeAll(); gate.unlock(); fail("LOCAL_ASR_PROTOCOL"); return }
        var lines: [String] = []
        while let end = outputBytes.firstIndex(of: 10) {
            if let line = String(data: outputBytes.prefix(upTo: end), encoding: .utf8) {
                lines.append(line)
            }
            outputBytes.removeSubrange(...end)
        }
        gate.unlock()
        for line in lines {
            if line == "SIMAI_READY" {
                gate.lock()
                let notify = !ready && !disposed
                if notify { ready = true }
                gate.unlock()
                if notify { onEvent(.ready) }
            } else if line.hasPrefix("SIMAI_TEXT ") {
                let text = String(line.dropFirst("SIMAI_TEXT ".count).prefix(600))
                gate.lock()
                guard active, !disposed, !ignoreAfterGoodbye,
                      cursor >= speaking.count, Date() >= quietUntil else { gate.unlock(); continue }
                if transportSuspended {
                    if LocalCaptureConsent.revokes(text) { capture?.revoke() }
                    gate.unlock()
                    continue
                }
                if transcriptOnly {
                    if LocalCaptureConsent.revokes(text) { capture?.revoke() }
                    else { capture?.addCallerText(text) }
                    gate.unlock()
                    onEvent(.heard(text))
                    continue
                }
                if LocalCaptureConsent.revokes(text) {
                    capture?.revoke()
                    gate.unlock()
                    onEvent(.heard(text))
                    continue
                }
                let reply = policy.reply(to: text)
                capture?.addTurn(text, reply: reply, spokenText: activePhrases[reply])
                speaking = replyPCM[reply] ?? []
                replyEndpoint = speaking.isEmpty ? nil : ProcessInfo.processInfo.systemUptime
                replyLastAudible = lastAudibleCaller
                lastAudibleCaller = nil
                cursor = 0
                if reply == .goodbye { ignoreAfterGoodbye = true }
                gate.unlock()
                onEvent(.heard(text))
                onEvent(.status(reply == .goodbye ? "已礼貌告别，等待对方挂机" : "已识别来意，正在回复"))
            }
        }
    }

    /// Invoked only after the Android PCM handshake. No desktop audio output.
    func beginPassiveGPTCapture(_ capture: LocalCallCapture) -> Bool {
        gate.lock()
        guard ready, !disposed, !active else { gate.unlock(); return false }
        self.capture = capture
        transcriptOnly = true
        generation += 1; let epoch = generation
        active = true; transportSuspended = false; policy = LocalReceptionPolicy(); ignoreAfterGoodbye = false
        resetReplyTiming()
        speaking.removeAll(); cursor = 0; quietUntil = .distantPast
        gate.unlock()
        enqueueReset(epoch)
        return true
    }
    func beginCall(capture: LocalCallCapture? = nil) -> Bool {
        gate.lock()
        guard ready, !disposed, !active, let greeting = replyPCM[.greeting], !greeting.isEmpty else { gate.unlock(); return false }
        self.capture = capture
        transcriptOnly = false
        generation += 1; let epoch = generation
        active = true; transportSuspended = false; policy = LocalReceptionPolicy(); ignoreAfterGoodbye = false
        resetReplyTiming()
        speaking = greeting; cursor = 0; quietUntil = .distantPast
        gate.unlock()
        enqueueReset(epoch)
        onEvent(.status("本地接待已连接，正在播放接待问候"))
        return true
    }
    func suspendForTransportRecovery() {
        gate.lock()
        guard active, !disposed else { gate.unlock(); return }
        transportSuspended = true
        resetReplyTiming()
        generation += 1; let epoch = generation
        speaking.removeAll(); cursor = 0; quietUntil = .distantPast
        gate.unlock()
        enqueueReset(epoch)
    }
    func resumeAfterTransportRecovery() -> Bool {
        gate.lock(); defer { gate.unlock() }
        guard active, ready, !disposed, transportSuspended else { return false }
        transportSuspended = false
        quietUntil = Date().addingTimeInterval(0.25)
        return true
    }
    func endCall() {
        gate.lock()
        if !active { gate.unlock(); return }
        active = false; resetReplyTiming(); generation += 1; let epoch = generation
        capture = nil
        transcriptOnly = false
        speaking.removeAll(); cursor = 0
        gate.unlock()
        enqueueReset(epoch)
        onEvent(.status("本地接待已结束"))
    }
    private func enqueueReset(_ epoch: Int) {
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.gate.lock()
            let handle = (!self.disposed && self.generation == epoch) ? self.input?.fileHandleForWriting : nil
            self.gate.unlock()
            if let handle {
                do { try handle.write(contentsOf: Data([1])) }
                catch { self.fail("LOCAL_ASR_WRITE_FAILED") }
            }
        }
    }
    func feed(_ pcm: [UInt8], rms: Double? = nil) {
        guard pcm.count == 640 else { return }
        gate.lock()
        // First release uses half-duplex; no microphone and no echo path.
        guard active, ready, !disposed, !transportSuspended, !ignoreAfterGoodbye,
              (!transcriptOnly || capture?.isAuthorized == true), cursor >= speaking.count,
              Date() >= quietUntil, pending < 30 else { gate.unlock(); return }
        if !transcriptOnly, let rms, rms.isFinite, rms >= 0.012 {
            lastAudibleCaller = ProcessInfo.processInfo.systemUptime
        }
        pending += 1; let epoch = generation
        gate.unlock()
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.gate.lock()
            let handle = (!self.disposed && self.active && self.generation == epoch &&
                          self.cursor >= self.speaking.count) ? self.input?.fileHandleForWriting : nil
            self.gate.unlock()
            defer { self.gate.lock(); self.pending -= 1; self.gate.unlock() }
            guard let handle else { return }
            do {
                var data = Data([0]); data.append(contentsOf: pcm)
                try handle.write(contentsOf: data)
            } catch { self.fail("LOCAL_ASR_WRITE_FAILED") }
        }
    }
    // Socket write is not evidence that the far end heard the reply.
    func noteAudibleReplySent() {
        gate.lock()
        guard active, !disposed, !transportSuspended, let endpoint = replyEndpoint else {
            gate.unlock(); return
        }
        let caller = replyLastAudible
        replyEndpoint = nil
        replyLastAudible = nil
        gate.unlock()
        if let elapsed = CallQualityDiagnostics.milliseconds(from: endpoint, to: ProcessInfo.processInfo.systemUptime) {
            onEvent(.replyTiming(lastAudibleToEndpointMs: CallQualityDiagnostics.milliseconds(from: caller, to: endpoint),
                                 endpointToSocketMs: elapsed))
        }
    }

    private func resetReplyTiming() {
        lastAudibleCaller = nil
        replyEndpoint = nil
        replyLastAudible = nil
    }

    /// Called by the existing 20ms PSTN uplink pacer.
    func nextFrame() -> [UInt8] {
        gate.lock(); defer { gate.unlock() }
        var bytes = [UInt8](repeating: 0, count: 640)
        guard active, ready, !disposed, !transportSuspended, cursor < speaking.count else { return bytes }
        let n = min(640, speaking.count - cursor)
        bytes.replaceSubrange(0..<n, with: speaking[cursor..<(cursor+n)])
        cursor += n
        if cursor == speaking.count {
            quietUntil = Date().addingTimeInterval(0.25)
        }
        return bytes
    }
    func stop() { dispose(error: nil) }
    private func fail(_ code: String) { dispose(error: code) }
    private func dispose(error: String?) {
        gate.lock()
        guard !disposed else { gate.unlock(); return }
        disposed = true; ready = false; active = false
        speaking.removeAll(); replyPCM.removeAll(); defaultPCM.removeAll(); simPCM.removeAll(); outputBytes.removeAll()
        capture = nil
        resetReplyTiming()
        let child = process; let stdout = output; let stdin = input
        process = nil; input = nil; output = nil
        gate.unlock()
        stdout?.fileHandleForReading.readabilityHandler = nil
        if let child, child.isRunning { child.terminate() }
        writeQueue.async { try? stdin?.fileHandleForWriting.close() }
        if let error { onEvent(.failed(error)) }
    }
    deinit { stop() }

    /// Synthesize only fixed, non-private phrases into temporary AIFF files.
    /// The system voice never receives any caller transcript or raw audio.
    private static func renderFixedPhrase(_ text: String, canceled: () -> Bool) -> [UInt8]? {
        guard !canceled() else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("simai-tts-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { return nil }
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("reply.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Tingting", "-r", "190", "-o", url.path, text]
        say.standardOutput = FileHandle.nullDevice; say.standardError = FileHandle.nullDevice
        do { try say.run() } catch { return nil }
        let until = ProcessInfo.processInfo.systemUptime + 8
        while say.isRunning && ProcessInfo.processInfo.systemUptime < until && !canceled() {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if say.isRunning { say.terminate(); return nil }
        guard !canceled(), say.terminationStatus == 0,
              let file = try? AVAudioFile(forReading: url),
              file.length > 0, file.processingFormat.sampleRate > 0,
              Double(file.length) / file.processingFormat.sampleRate <= 15,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do { try file.read(into: buffer) } catch { return nil }
        guard let channels = buffer.floatChannelData, buffer.frameLength > 1 else { return nil }
        let frames = Int(buffer.frameLength)
        let n = Int(Double(frames) * 16000 / buffer.format.sampleRate)
        guard n > 320 && n <= 240000 else { return nil }
        var pcm = [UInt8](); pcm.reserveCapacity(n * 2)
        let ratio = buffer.format.sampleRate / 16000
        let count = Int(buffer.format.channelCount)
        guard count > 0 else { return nil }
        func sample(_ i: Int) -> Double {
            var total = 0.0
            for channel in 0..<count {
                total += Double(buffer.format.isInterleaved
                    ? channels[0][i * count + channel] : channels[channel][i])
            }
            return total / Double(count)
        }
        var peak = 0.0
        for i in 0..<n {
            let pos = Double(i) * ratio
            let a = min(frames - 1, Int(pos)), b = min(frames - 1, a + 1)
            let frac = pos - Double(a)
            let value = (sample(a) * (1-frac) + sample(b) * frac) * 0.75
            let safe = value.isFinite ? min(0.95, max(-0.95, value)) : 0
            peak = max(peak, abs(safe))
            let bits = UInt16(bitPattern: Int16(safe * 32767))
            pcm.append(UInt8(truncatingIfNeeded: bits)); pcm.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return peak > 0.003 ? pcm : nil
    }
}
#endif
