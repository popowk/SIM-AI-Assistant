#if os(macOS)
import Foundation
import CryptoKit
import Darwin
import SIMAICore

/// Explicitly enabled, authorized storage/forwarding. Only PCM
/// actually read/written by the telephone bridge is captured, not desktop audio.
final class LocalCallCapture {
    let recordAudio: Bool
    let gptMode: Bool
    private let webhook: WebhookSettings?
    private var callerNumber: String?
    private let callSession: String
    private let callSequence: Int
    private let gate = NSLock()
    private let began = Date()
    private let beganUptime = ProcessInfo.processInfo.systemUptime
    private var authorizedUptime: TimeInterval?
    private var firstIncomingUptime: TimeInterval?
    private var firstOutgoingUptime: TimeInterval?
    private var lastIncomingUptime: TimeInterval?
    private var lastOutgoingUptime: TimeInterval?
    private var rejectedFrames = 0
    private var downlinkProtocol = 1
    private var downlinkMissingFrames = 0
    private var transportRecoveries = 0
    private var segments = [RecordingAudioSegment(callerStart: 0, assistantStart: 0)]
    private var uplinkWriteFailures = 0
    private var uplinkAckSegments = 0
    private var uplinkAckSentFrames = 0
    private var uplinkAckAcceptedFrames = 0
    private var uplinkAckInvalidSegments = 0
    private var transportRecoveryGapMs = 0
    private var downlinkMaxSourceIntervalMs = 0
    private var callerGaps = PCMGapTracker()
    private var assistantGaps = PCMGapTracker()
    private let identifier: String
    private let observedConnectionUptime: TimeInterval?
    private let estimatedConnectionUptime: TimeInterval?
    private let checkpoint: CallRecordingCheckpoint
    private var pendingCaller = Data()
    private var pendingAssistant = Data()
    private var allowed = false
    private var revoked = false
    private var finalized = false
    private var incoming = Data()
    private var outgoing = Data()
    private var turns: [String] = []
    // Bound memory even for longer calls. Transcript-only mode retains only
    // caller PCM in RAM until the offline review; it never checkpoints audio.
    private let limit = 16_000 * 2 * CallAudioSessionPolicy.captureBufferSeconds

    init(recordAudio: Bool, webhook: WebhookSettings?, gptMode: Bool = false,
         callerNumber: String? = nil, callSession: String = "", callSequence: Int = 0,
         observedConnectionUptime: TimeInterval? = nil, estimatedConnectionUptime: TimeInterval? = nil) {
        let id = UUID().uuidString
        self.identifier = id
        self.checkpoint = CallRecordingCheckpoint(root: Self.directory, identifier: id)
        self.recordAudio = recordAudio
        self.gptMode = gptMode
        self.webhook = webhook
        self.callerNumber = CallRecordNumber.validated(callerNumber)
        self.callSession = callSession
        self.callSequence = callSequence
        self.observedConnectionUptime = observedConnectionUptime
        self.estimatedConnectionUptime = estimatedConnectionUptime
    }
    var isAuthorized: Bool { gate.lock(); defer { gate.unlock() }; return allowed && !finalized }
    @discardableResult
    func authorize() -> Bool {
        gate.lock(); defer { gate.unlock() }
        guard !finalized, !revoked else { return false }
        if !allowed { authorizedUptime = ProcessInfo.processInfo.systemUptime }
        allowed = true
        return true
    }
    func revoke() {
        gate.lock()
        allowed = false; revoked = true
        incoming.removeAll(); outgoing.removeAll(); turns.removeAll()
        pendingCaller.removeAll(); pendingAssistant.removeAll()
        if recordAudio { checkpoint.discard() }
        gate.unlock()
    }
    func noteTransportRecovery(gapMs: Int) {
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized else { return }
        if recordAudio {
            segments.append(RecordingAudioSegment(callerStart: incoming.count / 640, assistantStart: outgoing.count / 640))
        }
        transportRecoveries += 1
        transportRecoveryGapMs += max(0, gapMs)
    }
    func noteUplinkAcknowledgment(sent: Int, accepted: Int?) {
        gate.lock(); defer { gate.unlock() }
        // Count only authorized sessions; these are transport-wide statistics
        // and may include frames before recording authorization.
        guard allowed, !finalized else { return }
        uplinkAckSegments += 1
        guard let accepted, accepted >= 0, accepted <= sent else {
            uplinkAckInvalidSegments += 1
            return
        }
        uplinkAckSentFrames += sent
        uplinkAckAcceptedFrames += accepted
    }
    func noteUplinkWriteFailure() {
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized else { return }
        uplinkWriteFailures += 1
    }
    func setDownlinkProtocol(_ version: Int) {
        gate.lock(); defer { gate.unlock() }
        downlinkProtocol = version
    }
    func noteDownlinkSequence(missing: Int, sourceGapMs: Int) {
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized else { return }
        downlinkMissingFrames += missing
        downlinkMaxSourceIntervalMs = max(downlinkMaxSourceIntervalMs, sourceGapMs)
    }
    func append(_ bytes: [UInt8], uplink: Bool) {
        guard bytes.count == 640, recordAudio || (!uplink && webhook != nil) else { return }
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if uplink {
            _ = assistantGaps.observe(now)
            if firstOutgoingUptime == nil { firstOutgoingUptime = now }
            if outgoing.count + bytes.count <= limit {
                if segments[segments.count - 1].assistantFirst == nil { segments[segments.count - 1].assistantFirst = now }
                outgoing.append(contentsOf: bytes)
                lastOutgoingUptime = now
                pendingAssistant.append(contentsOf: bytes)
                if pendingAssistant.count >= 32_000 {
                    checkpoint.enqueue(pendingAssistant, uplink: true)
                    pendingAssistant.removeAll(keepingCapacity: true)
                }
            } else { rejectedFrames += 1 }
        } else {
            _ = callerGaps.observe(now)
            if firstIncomingUptime == nil { firstIncomingUptime = now }
            if incoming.count + bytes.count <= limit {
                if recordAudio && segments[segments.count - 1].callerFirst == nil { segments[segments.count - 1].callerFirst = now }
                incoming.append(contentsOf: bytes)
                lastIncomingUptime = now
                if recordAudio {
                    pendingCaller.append(contentsOf: bytes)
                    if pendingCaller.count >= 32_000 {
                        checkpoint.enqueue(pendingCaller, uplink: false)
                        pendingCaller.removeAll(keepingCapacity: true)
                    }
                }
            } else { rejectedFrames += 1 }
        }
    }
    func addTurn(_ heard: String, reply: LocalReceptionPolicy.Reply, spokenText: String? = nil) {
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized, turns.count < 180 else { return }
        let clean = reply == .noSensitive ? "（涉及敏感信息，已省略）" : String(heard.prefix(600))
        let custom = spokenText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        turns.append("来电者：" + clean + "\n助理：" + (custom.isEmpty ? reply.text : String(custom.prefix(100))))
    }
    func addCallerText(_ heard: String) {
        gate.lock(); defer { gate.unlock() }
        guard allowed, !finalized, turns.count < 180 else { return }
        let clean = String(heard.prefix(600))
        let sensitive = ["验证码", "密码", "银行卡", "支付密码"].contains { clean.contains($0) }
        turns.append("来电者：" + (sensitive ? "（涉及敏感信息，已省略）" : clean))
    }
    static var directory: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("SIM-AI-Assistant/CallRecordings", isDirectory: true)
    }
    /// Metadata only: no audio, authorization, transport or capture changes.
    func acceptLateCallerNumber(_ number: String?, session: String, sequence: Int) {
        guard let value = CallRecordNumber.lateNumber(number, session: session, sequence: sequence,
                                                      archiveSession: callSession, archiveSequence: callSequence) else { return }
        gate.lock(); defer { gate.unlock() }
        guard !finalized, !revoked, callerNumber == nil else { return }
        callerNumber = value
    }

    private func archivedCallerNumber() -> String? {
        gate.lock(); defer { gate.unlock() }
        return callerNumber
    }

    /// Returns a fixed, non-content status. No audio/text/URL is logged.
    func finish(reason: String, receivedFrames: Int, sentFrames: Int, endedAt: TimeInterval) async -> (status: String, metrics: [String: String]) {
        let payload = take(endedAt: endedAt)
        guard let payload else { return ("未授权或已停止：未保存、未转发", [:]) }
        let savedCallerNumber = archivedCallerNumber()
        // Complete the private recovery spool before the potentially slow
        // second-pass recognizer. Normal archives remain the source of truth.
        let checkpointOK = recordAudio ? checkpoint.flush() : false
        let callerPCM = payload.0
        let review: [String]? = (recordAudio || webhook != nil) && !callerPCM.isEmpty
            ? await Task.detached(priority: .utility) { Self.reviewCallerPCM(callerPCM) }.value
            : nil
        // An opt-out detected during the post-call review must also prevent
        // storage and forwarding. Never reauthorize an already revoked call.
        if review?.contains(where: LocalCaptureConsent.revokes) == true {
            revoke()
            return ("检测到停止录音或转发意愿：未保存、未转发", [:])
        }
        guard mayPersistAfterReview() else { return ("未授权或已停止：未保存、未转发", [:]) }
        let reviewed: [String] = (review ?? []).map { (line: String) -> String in
            let sensitive = ["验证码", "密码", "转账", "银行卡", "支付密码"].contains { line.contains($0) }
            return sensitive ? "（涉及敏感信息，已省略）" : String(line.prefix(600))
        }
        let reviewText = reviewed.isEmpty ? "" : "\n\n挂机后复核来电者文字（可能有误）：\n" + reviewed.joined(separator: "\n")
        let text = (gptMode ? "【SIM AI GPT 电话接待 · 本地识别来电者】" : "【SIM AI 本地电话接待】") + "\n记录编号：" + identifier + "\n时间：" + began.formatted() + "\n实时接待记录（可能有误）：\n" + payload.2.joined(separator: "\n\n") + reviewText
        var statuses: [String] = []
        // Only fixed numeric fields are copied to the diagnostic log. No
        // file names, record IDs, raw PCM, recognized speech or webhook URLs.
        var diagnosticMetrics = CallQualityDiagnostics.numericFields(payload.3)
        diagnosticMetrics["streamReceivedFrames"] = String(max(0, receivedFrames))
        diagnosticMetrics["streamSentFrames"] = String(max(0, sentFrames))
        diagnosticMetrics["recordAudioEnabled"] = recordAudio ? "true" : "false"
        if recordAudio || webhook != nil {
            statuses.append(review == nil ? "复核未完成，保留实时文字" : (reviewed.isEmpty ? "复核未识别到文字" : "挂机后复核完成"))
        }
        if recordAudio {
            do {
                let fm = FileManager.default
                let dir = Self.directory.appendingPathComponent(identifier, isDirectory: true)
                try fm.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try Self.write(Self.wav(payload.0), to: dir.appendingPathComponent("caller.wav"))
                try Self.write(Self.wav(payload.1), to: dir.appendingPathComponent("assistant.wav"))
                let pads = payload.4
                var alignedCaller = Data(repeating: 0, count: pads.caller * 640) + payload.0
                var alignedAssistant = Data(repeating: 0, count: pads.assistant * 640) + payload.1
                let placements = RecordingSegmentTimeline.placements(segments: payload.5,
                    callerFrames: payload.0.count / 640, assistantFrames: payload.1.count / 640)
                if let placements {
                    alignedCaller = Self.place(payload.0, placements: placements, uplink: false)
                    alignedAssistant = Self.place(payload.1, placements: placements, uplink: true)
                }
                let mixed = Self.mix(alignedCaller, alignedAssistant)
                try Self.write(Self.wav(mixed), to: dir.appendingPathComponent("mixed.wav"))
                try Self.write(Data(text.utf8), to: dir.appendingPathComponent("transcript.txt"))
                var metadata = payload.3
                // Local authorized archive only, after diagnostic metrics
                // were extracted. Do not persist unknown or invalid numbers.
                if let number = savedCallerNumber {
                    metadata["callerNumber"] = number
                }
                metadata["mixedAlignment"] = placements == nil ? "FIRST_FRAME_ONLY_FALLBACK" : "PER_TRANSPORT_SEGMENT_MAC_TIMING_ESTIMATE"
                metadata["mixedDurationMs"] = mixed.count / 32
                diagnosticMetrics["mixedDurationMs"] = String(mixed.count / 32)
                metadata["mixedSegmentPlacements"] = placements?.map { placement in
                    ["callerRawStartFrame": placement.callerRange.lowerBound,
                     "callerRawFrameCount": placement.callerRange.count,
                     "assistantRawStartFrame": placement.assistantRange.lowerBound,
                     "assistantRawFrameCount": placement.assistantRange.count,
                     "callerMixedStartFrame": placement.callerAt,
                     "assistantMixedStartFrame": placement.assistantAt]
                } ?? []
                metadata["streamReceivedFrames"] = max(0, receivedFrames)
                metadata["streamSentFrames"] = max(0, sentFrames)
                metadata["endReason"] = reason
                metadata["checkpointStatus"] = checkpointOK ? "FLUSHED" : "UNAVAILABLE_OR_FAILED"
                metadata["reviewStatus"] = review == nil ? "FAILED_OR_UNAVAILABLE" : (reviewed.isEmpty ? "NO_TEXT" : "COMPLETED")
                try Self.write(try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]),
                    to: dir.appendingPathComponent("recording-info.json"))
                let rx = payload.0.count / 640, tx = payload.1.count / 640
                let coverage = rx == 0 || tx == 0 || rx != receivedFrames || tx != sentFrames
                    ? "；存在未保存帧（可能含授权前音频），请查看录音详情" : ""
                checkpoint.discard()
                diagnosticMetrics["archiveSaved"] = "true"
                statuses.append(String(format: "录音已保存：来电 %.2f 秒 / 助理 %.2f 秒", Double(rx) * 0.02, Double(tx) * 0.02) + coverage)
            } catch {
                diagnosticMetrics["archiveSaved"] = "false"
                statuses.append(checkpointOK ? "正式存档失败，已保留本地应急录音，请检查存储空间" : "本地保存失败，请检查存储权限或空间")
            }
        }
        if let webhook {
            let notification = "来电号码：" + (savedCallerNumber ?? "未知或未授权") + "\n" + text
            let message = payload.2.isEmpty && reviewed.isEmpty ? notification + "（未识别到有效文字）" : notification
            let outcome = await CallWebhookOutbox.shared.enqueue(id: identifier, text: message, settings: webhook)
            statuses.append(outcome)
        }
        return (statuses.joined(separator: "；"), diagnosticMetrics)
    }
    private func mayPersistAfterReview() -> Bool {
        gate.lock(); defer { gate.unlock() }
        return allowed && !revoked
    }

    private func take(endedAt: TimeInterval) -> (Data, Data, [String], [String: Any], (caller: Int, assistant: Int), [RecordingAudioSegment])? {
        gate.lock(); defer { gate.unlock() }
        guard !finalized else { return nil }
        finalized = true
        guard allowed else { return nil }
        func offset(_ stamp: TimeInterval?) -> Any {
            guard let stamp else { return NSNull() }
            return Int(max(0, stamp - beganUptime) * 1000)
        }
        func connectionDelay(_ start: TimeInterval?, _ first: TimeInterval?) -> Any {
            guard let start, let first, first >= start else { return NSNull() }
            return Int((first - start) * 1000)
        }
        let pads = CallRecordingTiming.leadingFrames(caller: firstIncomingUptime, assistant: firstOutgoingUptime)
        if recordAudio {
            if !pendingCaller.isEmpty { checkpoint.enqueue(pendingCaller, uplink: false) }
            if !pendingAssistant.isEmpty { checkpoint.enqueue(pendingAssistant, uplink: true) }
            pendingCaller.removeAll(); pendingAssistant.removeAll()
        }
        let metadata: [String: Any] = [
            "schema": 3, "sampleRate": 16000, "frameMilliseconds": 20,
            "callerFrames": incoming.count / 640, "assistantFrames": outgoing.count / 640,
            "callerDurationMs": incoming.count / 32, "assistantDurationMs": outgoing.count / 32,
            "captureWindowMs": Int(max(0, endedAt - beganUptime) * 1000),
            "authorizedOffsetMs": offset(authorizedUptime),
            "callerFirstFrameOffsetMs": offset(firstIncomingUptime),
            "assistantFirstFrameOffsetMs": offset(firstOutgoingUptime),
            "callerLastFrameOffsetMs": offset(lastIncomingUptime),
            "assistantLastFrameOffsetMs": offset(lastOutgoingUptime),
            "streamEndOffsetMs": offset(endedAt),
            "callerLastFrameToStreamEndMs": CallQualityDiagnostics.milliseconds(from: lastIncomingUptime, to: endedAt).map { $0 as Any } ?? NSNull(),
            "assistantLastFrameToStreamEndMs": CallQualityDiagnostics.milliseconds(from: lastOutgoingUptime, to: endedAt).map { $0 as Any } ?? NSNull(),
            "tailTimingReference": "MAC_LAST_STORED_FRAME_TO_STREAM_TEARDOWN_NOT_PHONE_HANGUP",
            "bufferLimitRejectedFrames": rejectedFrames,
            "uplinkSocketWriteFailures": uplinkWriteFailures,
            "uplinkVerificationScope": downlinkProtocol == 3 ? "LAST_ANDROID_AUDIOTRACK_WRITE_ACK_NOT_FAR_END_PLAYBACK" : "MAC_SOCKET_WRITE_ONLY_NOT_PHONE_PLAYBACK_ACK",
            "uplinkAckSegments": uplinkAckSegments,
            "uplinkAckUnavailableSegments": uplinkAckInvalidSegments,
            "uplinkAckComparableSentFrames": uplinkAckSentFrames,
            "uplinkAckAcceptedFrames": uplinkAckAcceptedFrames,
            "uplinkAckUnconfirmedFrames": uplinkAckSentFrames - uplinkAckAcceptedFrames,
            "callerArrivalGapCount": callerGaps.count, "callerMaxArrivalGapMs": callerGaps.maxGapMs,
            "assistantArrivalGapCount": assistantGaps.count, "assistantMaxArrivalGapMs": assistantGaps.maxGapMs,
            "arrivalGapInterpretation": "TIMING_ONLY_NOT_PACKET_LOSS",
            "downlinkProtocolVersion": downlinkProtocol,
            "transportRecoveryCount": transportRecoveries,
            "transportRecoveryGapMs": transportRecoveryGapMs,
            "transportRecoveryGapReference": "MAC_DISCONNECT_DETECTED_TO_NEW_HANDSHAKE",
            "downlinkSequenceScope": "PER_TRANSPORT_SEGMENT",
            "downlinkSequenceMissingFrames": downlinkProtocol >= 2 ? downlinkMissingFrames as Any : NSNull(),
            "downlinkMaxPhoneReadIntervalMs": downlinkProtocol >= 2 ? downlinkMaxSourceIntervalMs as Any : NSNull(),
            "downlinkSequenceInterpretation": "FRAMED_STREAM_ONLY_NOT_HARDWARE_SAMPLE_LOSS",
            "offsetReference": "captureObjectCreatedNotPhoneConnected",
            "estimatedConnectToCallerFirstFrameMs": connectionDelay(estimatedConnectionUptime, firstIncomingUptime),
            "observedOffhookToCallerFirstFrameMs": connectionDelay(observedConnectionUptime, firstIncomingUptime),
            "estimatedConnectToAssistantFirstFrameMs": connectionDelay(estimatedConnectionUptime, firstOutgoingUptime),
            "connectionEstimateMethod": "PHONE_EVENT_RELATIVE_TO_SNAPSHOT_AT_MAC_RECEIPT_NOT_RTT_CORRECTED",
            "mixedCallerLeadingFrames": pads.caller, "mixedAssistantLeadingFrames": pads.assistant,
            "mixedAlignment": "FIRST_FRAME_ONLY"
        ]
        let result = (incoming, outgoing, turns, metadata, pads, segments)
        incoming.removeAll(); outgoing.removeAll(); turns.removeAll()
        return result
    }

    /// Run a separate offline recognizer on authorized caller PCM, including
    /// audio skipped by the live half-duplex response engine. No network, no
    /// new speech generation and no caller audio written to temporary files.
    private static func reviewCallerPCM(_ pcm: Data) -> [String]? {
        guard !pcm.isEmpty, pcm.count % 640 == 0, LocalModelStore.validate(),
              let root = Bundle.main.resourceURL?.appendingPathComponent("LocalReception") else { return nil }
        let executable = root.appendingPathComponent("simai-local-asr")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        let process = Process(), input = Pipe()
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("simai-asr-review-" + UUID().uuidString, isDirectory: true)
        do { try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { return nil }
        defer { try? fm.removeItem(at: temp) }
        let outputURL = temp.appendingPathComponent("output")
        guard fm.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = try? FileHandle(forUpdating: outputURL) else { return nil }
        defer { try? output.close() }
        // The descriptor remains valid, but no transcript file remains on disk
        // if the process is interrupted.
        guard (try? fm.removeItem(at: outputURL)) != nil else { return nil }
        process.executableURL = executable
        process.arguments = [LocalModelStore.directory.path]
        process.standardInput = input; process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            defer { try? writer.close(); done.signal() }
            do {
                var packet = Data()
                packet.reserveCapacity((pcm.count / 640 + 200) * 641)
                for start in stride(from: 0, to: pcm.count, by: 640) {
                    packet.append(0)
                    packet.append(pcm[start..<(start + 640)])
                }
                // Feed trailing silence so endpoint-based decoders can emit
                // the final words even when the caller hangs up mid-sentence.
                let silentFrame = Data(repeating: 0, count: 641)
                for _ in 0..<200 { packet.append(silentFrame) }
                try writer.write(contentsOf: packet)
            } catch { }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + min(180.0, max(30.0, Double(pcm.count) / 32_000.0 * 0.5 + 20.0))
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        guard done.wait(timeout: .now() + 1) == .success, process.terminationStatus == 0,
              let count = try? output.seekToEnd(), count <= 262_144,
              (try? output.seek(toOffset: 0)) != nil,
              let data = try? output.readToEnd(),
              let text = String(data: data, encoding: .utf8),
              text.contains("SIMAI_READY") else { return nil }
        return text.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("SIMAI_TEXT ") }
            .map { String($0.dropFirst("SIMAI_TEXT ".count)) }
    }

    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    private static func place(_ raw: Data, placements: [RecordingSegmentTimeline.Placement], uplink: Bool) -> Data {
        var output = Data()
        for placement in placements {
            let range = uplink ? placement.assistantRange : placement.callerRange
            let start = (uplink ? placement.assistantAt : placement.callerAt) * 640
            guard !range.isEmpty else { continue }
            if output.count < start { output.append(Data(repeating: 0, count: start - output.count)) }
            let bytes = (range.lowerBound * 640)..<(range.upperBound * 640)
            output.append(raw.subdata(in: bytes))
        }
        return output
    }

    private static func mix(_ incoming: Data, _ outgoing: Data) -> Data {
        let a = [UInt8](incoming), b = [UInt8](outgoing)
        let count = max(a.count, b.count)
        var result = Data(); result.reserveCapacity(count)
        func sample(_ bytes: [UInt8], _ offset: Int) -> Int32 {
            guard offset + 1 < bytes.count else { return 0 }
            return Int32(Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)))
        }
        for offset in stride(from: 0, to: count - count % 2, by: 2) {
            let sum = sample(a, offset) + sample(b, offset)
            let bits = UInt16(bitPattern: Int16(clamping: sum))
            result.append(UInt8(truncatingIfNeeded: bits))
            result.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return result
    }
    static func wav(_ pcm: Data) -> Data {
        var d = Data()
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "RIFF".utf8); u32(UInt32(36 + pcm.count))
        d.append(contentsOf: "WAVEfmt ".utf8); u32(16); u16(1); u16(1)
        u32(16000); u32(32000); u16(2); u16(16)
        d.append(contentsOf: "data".utf8); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    enum WebhookDelivery {
        case confirmed, retryable, uncertain
    }

    // One network attempt. The durable outbox controls retries so a timeout
    // after a POST cannot immediately cause a second copy of the transcript.
    static func sendWebhookOnce(_ text: String, settings: WebhookSettings) async -> WebhookDelivery {
        guard let provider = settings.provider, let url = URL(string: settings.webhook.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .retryable }
        let bounded = provider.boundedText(text)
        var payload: [String: Any]
        if provider == .wecom {
            payload = ["msgtype": "text", "text": ["content": bounded]]
        } else {
            payload = ["msg_type": "text", "content": ["text": bounded]]
        }
        if provider == .feishu && !settings.signingSecret.isEmpty {
            let timestamp = String(Int(Date().timeIntervalSince1970))
            let key = SymmetricKey(data: Data((timestamp + "\n" + settings.signingSecret).utf8))
            payload["timestamp"] = timestamp
            payload["sign"] = Data(HMAC<SHA256>.authenticationCode(for: Data(), using: key)).base64EncodedString()
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return .retryable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.timeoutInterval = 10
        request.httpBody = body
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .uncertain }
            if http.statusCode == 429 { return .retryable }
            guard http.statusCode == 200 else { return .uncertain }
            switch WebhookAcknowledgment.parse(data, provider: provider) {
            case .confirmed: return .confirmed
            case .rejected: return .retryable
            case .uncertain: return .uncertain
            }
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .retryable
            default:
                // A server may already have accepted the POST even when
                // its acknowledgment is lost. No automatic resend.
                return .uncertain
            }
        } catch { return .uncertain }
    }
}
#endif
