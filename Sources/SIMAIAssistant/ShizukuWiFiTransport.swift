#if os(macOS)
import Foundation
import Network
import Security
import CryptoKit
import Darwin
import SIMAICore

struct ShizukuAPKUpdateOutcome: Sendable {
    let succeeded: Bool
    let status: String
    let installedVersion: String?
    let didInstall: Bool
    let permissions: CompanionPermissions?
    let needsVerification: Bool
    let previousUpdateTime: Int64?
    init(succeeded: Bool, status: String, installedVersion: String? = nil, didInstall: Bool = false, permissions: CompanionPermissions? = nil,
         needsVerification: Bool = false, previousUpdateTime: Int64? = nil) {
        self.succeeded = succeeded
        self.status = status
        self.installedVersion = installedVersion
        self.didInstall = didInstall
        self.permissions = permissions
        self.needsVerification = needsVerification
        self.previousUpdateTime = previousUpdateTime
    }
}

struct ShizukuWiFiCredentials: Codable, Sendable {
    let pin: String
    let token: String
    init?(code: String) {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2, parts.allSatisfy({ String($0).range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }) else { return nil }
        pin = String(parts[0]); token = String(parts[1])
    }
    static func load() -> Self? {
        guard let value = AssistantCredentialStore.wifi() else { return nil }
        return Self(code: value.pin + ":" + value.token)
    }
    func save() -> Bool {
        do { try AssistantCredentialStore.saveWiFi(self); return true }
        catch { return false }
    }
    static func clear() -> Bool {
        do { try AssistantCredentialStore.clearWiFi(); return true }
        catch { return false }
    }
    func matches(_ trust: SecTrust) -> Bool {
        guard let cert = SecTrustGetCertificateAtIndex(trust, 0) else { return false }
        let digest = SHA256.hash(data: SecCertificateCopyData(cert) as Data)
        return digest.map { String(format: "%02x", $0) }.joined() == pin
    }
}

enum WiFiControlError: String, LocalizedError {
    case invalidRequest, networkUnavailable, certificateMismatch, tlsHandshakeFailed, timedOut, invalidResponse, authenticationRejected
    var errorDescription: String? {
        switch self {
        case .invalidRequest: return "无线请求无效"
        case .networkUnavailable: return "无法连接手机 TLS 端口（检查局域网权限、网络与手机服务）"
        case .certificateMismatch: return "手机 TLS 证书与已信任证书不一致，请重新建立信任"
        case .tlsHandshakeFailed: return "手机 TLS 握手失败，请查看手机诊断"
        case .timedOut: return "手机安全连接超时"
        case .invalidResponse: return "手机返回的状态数据无效"
        case .authenticationRejected: return "手机拒绝无线认证，请重新无线配对"
        }
    }
}

struct WiFiStatusFailure: Error {
    let stage: String
    let cause: WiFiControlError
}

struct ShizukuWiFiTransport: Sendable {
    let host: String
    let endpoint: NWEndpoint
    let credentials: ShizukuWiFiCredentials
    static let port: UInt16 = 18766
    init?(host: String, credentials: ShizukuWiFiCredentials?, service: NWEndpoint? = nil) {
        let ip = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard BridgeRetryPolicy.validWirelessEndpoint(ip + ":18766"), let credentials else { return nil }
        self.host = ip; self.credentials = credentials
        self.endpoint = service ?? .hostPort(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: Self.port)!)
    }

    func request(_ path: String, method: String = "GET", session: String = "", sequence: Int = 0, manualAnswer: Bool = false, jsonBody: Data? = nil) async throws -> (Int, Data) {
        // Direct TLS, the same pinned connection policy as the PCM stream.
        // Avoid URLSession/ATS/proxy handling of an IP-address self-signed server.
        guard (method == "GET" || method == "POST"), path.hasPrefix("/"),
              path.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              !session.contains("\r"), !session.contains("\n"),
              jsonBody == nil || (method == "POST" && (["/sms/config", "/sms/send", "/pair/start", "/pair/reveal", "/pair/claim"].contains(path)) &&
                                  (2...4096).contains(jsonBody?.count ?? 0)) else { throw WiFiControlError.invalidRequest }
        var header = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(Self.port)\r\nX-SIMAI-Token: \(credentials.token)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if method == "POST" {
            header += "X-SIMAI-Expected-Session: \(session)\r\nX-SIMAI-Expected-Sequence: \(sequence)\r\nContent-Length: \(jsonBody?.count ?? 0)\r\n"
            if jsonBody != nil { header += "Content-Type: application/json\r\n" }
        }
        if manualAnswer && method == "POST" && path == "/call/answer" {
            header += "X-SIMAI-Answer-Mode: manual\r\n"
        }
        header += "\r\n"
        var requestBytes = Data(header.utf8)
        if let jsonBody { requestBytes.append(jsonBody) }
        let bytes = requestBytes
        let statusRead = method == "GET" && path.hasPrefix("/events?since=")
        return try await Task.detached(priority: .userInitiated) {
            try ShizukuTLSRelay.controlRequest(endpoint: endpoint, credentials: credentials, request: bytes, statusRead: statusRead)
        }.value
    }

    /// Upload the embedded Companion APK over the already trusted, pinned
    /// Shizuku TLS channel. The phone validates package, version, SHA-256 and
    /// signing identity before invoking its shell installer.
    func installCompanionAPK(at url: URL, expectedVersionCode: Int,
                             reinstallTest: Bool = false) async -> ShizukuAPKUpdateOutcome {
        guard expectedVersionCode > 0,
              url.pathExtension.lowercased() == "apk",
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sizeNumber = attributes[.size] as? NSNumber else {
            return .init(succeeded: false, status: "内置 APK 不存在或版本信息无效")
        }
        let size = sizeNumber.int64Value
        guard size > 0, size <= 80 * 1024 * 1024 else {
            return .init(succeeded: false, status: "APK 文件大小异常，已取消更新")
        }
        let before: CompanionInspectionPolicy.WiFiInspection
        do {
            let (versionStatus, versionData) = try await request("/app/version")
            if versionStatus == 404 {
                return .init(succeeded: false,
                             status: "手机 Companion 版本过旧；请先通过 USB ADB 安装一次 v0.3.45，之后即可使用 Shizuku Wi-Fi 更新")
            }
            guard let observed = CompanionInspectionPolicy.decodeWiFi(status: versionStatus, data: versionData) else {
                return .init(succeeded: false, status: "无法确认手机 Companion 版本；请检查 Shizuku Wi-Fi 连接")
            }
            before = observed
        } catch {
            return .init(succeeded: false,
                         status: (error as? WiFiControlError)?.errorDescription ?? "无法读取手机 Companion 版本")
        }
        if reinstallTest {
            guard before.reinstallTestSupported, before.version.code == expectedVersionCode,
                  let previous = before.lastUpdateTime, previous > 0 else {
                return .init(succeeded: false, status: "请先安装与内置版本一致且支持测试的新版 APK")
            }
        } else if before.version.code >= expectedVersionCode {
            let label = before.version.label
            return .init(succeeded: before.version.code == expectedVersionCode,
                         status: before.version.code == expectedVersionCode
                            ? "手机已是内置版本：\(label)"
                            : "手机版本高于 Mac 内置 APK：\(label)，为防止降级未安装",
                         installedVersion: label, permissions: before.permissions)
        }

        let digest: String
        do { digest = try Self.sha256File(at: url) }
        catch { return .init(succeeded: false, status: "读取 APK 校验值失败") }

        let header = "POST /app/update HTTP/1.1\r\nHost: \(host):\(Self.port)\r\n" +
            "X-SIMAI-Token: \(credentials.token)\r\n" +
            "X-SIMAI-APK-SHA256: \(digest)\r\n" +
            "X-SIMAI-APK-Version-Code: \(expectedVersionCode)\r\n" +
            (reinstallTest ? "X-SIMAI-APK-Reinstall-Test: 1\r\n" : "") +
            "Content-Type: application/vnd.android.package-archive\r\n" +
            "Content-Length: \(size)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var uploadStarted = false
        do {
            uploadStarted = true
            let (status, data) = try await Task.detached(priority: .userInitiated) {
                try ShizukuTLSRelay.uploadFile(endpoint: self.endpoint, credentials: self.credentials,
                                               header: Data(header.utf8), fileURL: url,
                                               expectedSize: size)
            }.value
            if status != 200 && status != 202 {
                if CompanionAPKUpdateReply.isDefiniteRejection(CompanionAPKUpdateReply.code(from: data)) {
                    return .init(succeeded: false, status: Self.updateFailureMessage(status: status, data: data))
                }
                if let verified = await waitForInstalledVersion(expectedVersionCode: expectedVersionCode, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil) {
                    let label = verified.version.label
                    return .init(succeeded: true, status: "更新后已确认手机版本：\(label)",
                                 installedVersion: label, didInstall: true, permissions: verified.permissions)
                }
                return .init(succeeded: false, status: Self.updateFailureMessage(status: status, data: data),
                             needsVerification: true, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil)
            }
            if let verified = await waitForInstalledVersion(expectedVersionCode: expectedVersionCode, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil) {
                let label = verified.version.label
                return .init(succeeded: true, status: "Shizuku Wi-Fi 更新成功：\(label)",
                             installedVersion: label, didInstall: true, permissions: verified.permissions)
            }
            return .init(succeeded: false,
                         status: "手机已收到更新请求，但尚未确认安装版本；请等待手机服务恢复后重新检查，勿重复卸载或清除数据",
                         needsVerification: true, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil)
        } catch {
            if uploadStarted,
               let verified = await waitForInstalledVersion(expectedVersionCode: expectedVersionCode, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil) {
                let label = verified.version.label
                return .init(succeeded: true, status: "更新后已重新连接并确认版本：\(label)",
                             installedVersion: label, didInstall: true, permissions: verified.permissions)
            }
            let reason = (error as? WiFiControlError)?.errorDescription ?? "Shizuku Wi-Fi 连接中断"
            return .init(succeeded: false, status: reason + "；尚未确认安装结果，保持原信任连接并自动恢复检测；不会重复安装",
                         needsVerification: true, previousUpdateTime: reinstallTest ? before.lastUpdateTime : nil)
        }
    }

    func inspectCompanion() async -> CompanionInspectionPolicy.WiFiInspection? {
        do {
            let (status, data) = try await request("/app/version")
            return CompanionInspectionPolicy.decodeWiFi(status: status, data: data)
        } catch { return nil }
    }

    private func waitForInstalledVersion(expectedVersionCode: Int, previousUpdateTime: Int64? = nil) async -> CompanionInspectionPolicy.WiFiInspection? {
        for attempt in 0..<12 {
            if Task.isCancelled { return nil }
            if let installed = await inspectCompanion(),
               CompanionInspectionPolicy.confirmsInstallation(installed, expectedCode: expectedVersionCode,
                                                                  previousUpdateTime: previousUpdateTime) { return installed }
            if attempt < 11 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }
        return nil
    }

    private static func sha256File(at url: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func updateFailureMessage(status: Int, data: Data) -> String {
        let code = CompanionAPKUpdateReply.code(from: data)
        switch code {
        case "CALL_ACTIVE": return "手机正在通话，已拒绝更新；通话结束后再试"
        case "CALL_OR_TRUST_CHANGED": return "安装前手机状态或授权已变化，更新已取消"
        case "forbidden": return "手机拒绝连接授权，请确认已信任的手机"
        case "VERSION_METADATA_MISMATCH": return "APK 内置版本信息不一致，已取消安装"
        case "STAGE_OR_HASH_FAILED": return "手机暂存 APK 或 SHA-256 校验失败，已取消安装"
        case "INSTALL_VERIFY_FAILED", "INSTALL_SENT_VERIFY_PENDING", "SHELL_OPERATION_FAILED":
            return "安装结果尚未确认；将自动恢复连接检测，不重复安装"
        case "INSTALL_BUSY": return "手机已有 APK 更新任务正在执行"
        case "SHIZUKU_NOT_READY": return "Shizuku 未运行或未授权，请在手机启动官方 Shizuku"
        case "NOT_INSTALLED": return "Shizuku Wi-Fi 更新只覆盖现有安装；首次安装请使用 USB ADB"
        case "SIGNATURE_MISMATCH": return "APK 签名与手机现有版本不一致，已保留旧版和数据"
        case "VERSION_DOWNGRADE": return "检测到版本降级，已取消安装"
        case "APK_HASH_MISMATCH": return "APK SHA-256 校验失败，已取消安装"
        case "PACKAGE_MISMATCH": return "APK 包名不匹配，已取消安装"
        case "SECURE_KEYGUARD": return "手机处于有密码或安全凭据的锁屏状态，未执行安装"
        case "SCREEN_PREPARATION_FAILED": return "手机唤醒或解除无密码锁屏未成功，未执行安装"
        case "INSTALL_BLOCKED": return "Android 系统拒绝安装，已安全停止并保留旧版"
        case "INSTALL_CONFIRMATION_REQUIRED": return "手机系统需要确认安装；旧版本及数据保留，未自动重复安装"
        case "INSTALL_FAILED": return "手机系统未完成安装；请检查安装确认页面，旧版及数据保留"
        case "TEST_VERSION_MISMATCH": return "覆盖测试仅允许相同版本 APK"
        case "UPLOAD_OR_INSTALL_EXCEPTION": return "手机安装流程异常；请在重新连接后导出手机诊断"
        case "STORAGE_FULL": return "手机存储空间不足，旧版本未主动卸载"
        default: return "Shizuku Wi-Fi 更新失败（HTTP \(status)）；旧版本未主动卸载"
        }
    }

    /// Send only the user's saved configuration over pinned TLS to the
    /// already trusted Companion. Never use URL parameters, logs or argv.
    func syncWebhookSettings(_ settings: WebhookSettings) async -> WebhookWiFiSyncOutcome {
        guard WebhookSettings.validWebhook(settings.webhook),
              settings.signingSecret.utf8.count <= 256,
              let body = WebhookWiFiConfiguration(webhook: settings.webhook,
                  secret: settings.signingSecret, enabled: settings.enabled).encoded() else {
            return .invalidSettings
        }
        do {
            let (status, data) = try await request("/sms/config", method: "POST", jsonBody: body)
            return WebhookWiFiSyncOutcome.parse(status: status, body: data, expectedEnabled: settings.enabled)
        } catch let error as WiFiControlError {
            return error == .certificateMismatch ? .trustMismatch : .connectionFailed
        } catch {
            return .connectionFailed
        }
    }

    func clearPhoneDiagnostics() async -> String {
        do {
            let (status, data) = try await request("/diagnostics/clear", method: "POST")
            return PhoneDiagnosticClearReply.result(status: status, data: data)
        } catch {
            return "WIFI_CLEAR_NOT_CONFIRMED"
        }
    }

    func collectPhoneDiagnostics() async -> AndroidDiagnosticReport {
        do {
            let (status, data) = try await request("/diagnostics")
            switch status {
            case 404: return AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_OLD_APK")
            case 409: return AndroidDiagnosticReport(status: "SKIPPED_ACTIVE_CALL_OR_INSTALL")
            case 403: return AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_AUTH_REJECTED")
            case 200: return AndroidDiagnosticReport.parseWireless(data)
            default: return AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_UNAVAILABLE")
            }
        } catch {
            return AndroidDiagnosticReport(status: "WIFI_DIAGNOSTICS_CONNECTION_FAILED")
        }
    }

    func openAudio(session: String, sequence: Int) -> (Int32, [UInt8])? {
        guard UUID(uuidString: session) != nil, sequence > 0 else { return nil }
        guard let fd = ShizukuTLSRelay.connect(endpoint: endpoint, credentials: credentials) else { return nil }
        let header = "POST /audio/open HTTP/1.1\r\nHost: \(host):\(Self.port)\r\nX-SIMAI-Token: \(credentials.token)\r\nX-SIMAI-Expected-Session: \(session)\r\nX-SIMAI-Expected-Sequence: \(sequence)\r\nX-SIMAI-Audio-Protocol: 2\r\nX-SIMAI-Audio-Uplink-Ack: 1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        return (fd, Array(header.utf8))
    }
}

/// Local socket pair keeps the existing PCM frame reader/writer unchanged.
/// The only network connection is TLS with the physically approved pin.
private final class ShizukuTLSRelay {
    private let connection: NWConnection
    private let fd: Int32
    private let gate = NSLock()
    private var stopped = false

    private init(connection: NWConnection, fd: Int32) {
        self.connection = connection; self.fd = fd
    }

    private static func openConnection(endpoint: NWEndpoint, credentials: ShizukuWiFiCredentials, deadline: DispatchTime? = nil) throws -> NWConnection {
        let queue = DispatchQueue(label: "simai.shizuku.tls")
        let tls = NWProtocolTLS.Options()
        let pinRejected = RelayResult()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let matches = credentials.matches(sec_trust_copy_ref(trust).takeRetainedValue())
            if !matches { pinRejected.set(true) }
            complete(matches)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let connection = NWConnection(to: endpoint, using: parameters)
        let signal = DispatchSemaphore(value: 0)
        let connected = RelayResult()
        let tlsFailure = RelayResult()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: connected.set(true); signal.signal()
            case .failed(let error):
                if case .tls = error { tlsFailure.set(true) }
                signal.signal()
            case .waiting(let error):
                if case .tls = error { tlsFailure.set(true); signal.signal() }
            case .cancelled: signal.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        let completed = signal.wait(timeout: deadline ?? (.now() + 5)) == .success
        guard completed && connected.value else {
            connection.cancel()
            if pinRejected.value { throw WiFiControlError.certificateMismatch }
            if tlsFailure.value { throw WiFiControlError.tlsHandshakeFailed }
            throw completed ? WiFiControlError.networkUnavailable : WiFiControlError.timedOut
        }
        return connection
    }

    static func controlRequest(endpoint: NWEndpoint, credentials: ShizukuWiFiCredentials, request: Data,
                               statusRead: Bool) throws -> (Int, Data) {
        let deadline: DispatchTime? = statusRead ? .now() + BridgeRetryPolicy.statusTimeout : nil
        var stage = "CONNECT_TLS"
        do {
            let connection = try openConnection(endpoint: endpoint, credentials: credentials, deadline: deadline)
            defer { connection.cancel() }
            stage = "SEND"
            try sendData(request, over: connection, timeout: 6, deadline: deadline)
            stage = "RECEIVE"
            return try readResponse(from: connection, timeout: 6, statusDeadline: deadline)
        } catch let cause as WiFiControlError where statusRead {
            throw WiFiStatusFailure(stage: stage, cause: cause)
        }
    }

    /// Stream the APK in bounded chunks so an 80 MB package is never copied
    /// into one large in-memory HTTP request.
    static func uploadFile(endpoint: NWEndpoint, credentials: ShizukuWiFiCredentials,
                           header: Data, fileURL: URL, expectedSize: Int64) throws -> (Int, Data) {
        let connection = try openConnection(endpoint: endpoint, credentials: credentials)
        defer { connection.cancel() }
        try sendData(header, over: connection, timeout: 10)
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var sent: Int64 = 0
        let uploadDeadline = DispatchTime.now() + 120
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard DispatchTime.now() < uploadDeadline else { throw WiFiControlError.timedOut }
            sent += Int64(chunk.count)
            guard sent <= expectedSize else { throw WiFiControlError.invalidRequest }
            try sendData(chunk, over: connection, timeout: 20)
        }
        guard sent == expectedSize else { throw WiFiControlError.invalidRequest }
        return try readResponse(from: connection, timeout: 150)
    }

    private static func sendData(_ data: Data, over connection: NWConnection,
                                 timeout: TimeInterval, deadline: DispatchTime? = nil) throws {
        guard !data.isEmpty else { return }
        let signal = DispatchSemaphore(value: 0)
        let result = RelayResult()
        connection.send(content: data, completion: .contentProcessed { error in
            result.set(error == nil); signal.signal()
        })
        guard signal.wait(timeout: deadline ?? (.now() + timeout)) == .success else {
            throw WiFiControlError.timedOut
        }
        guard result.value else { throw WiFiControlError.networkUnavailable }
    }

    private static func readResponse(from connection: NWConnection,
                                     timeout: TimeInterval, statusDeadline: DispatchTime? = nil) throws -> (Int, Data) {
        let deadline = statusDeadline ?? (DispatchTime.now() + timeout)
        var received = Data()
        let delimiter = Data([13, 10, 13, 10])
        while received.count <= 262144 {
            if let split = received.range(of: delimiter) {
                guard split.lowerBound <= 8192,
                      let header = String(data: received[..<split.lowerBound], encoding: .ascii) else {
                    throw WiFiControlError.invalidResponse
                }
                let lines = header.components(separatedBy: "\r\n")
                guard let first = lines.first, first.hasPrefix("HTTP/1."),
                      let codeText = first.split(separator: " ").dropFirst().first,
                      let code = Int(codeText), (100...599).contains(code) else {
                    throw WiFiControlError.invalidResponse
                }
                let lengths = lines.dropFirst().filter { $0.lowercased().hasPrefix("content-length:") }
                guard lengths.count == 1,
                      let length = Int(lengths[0].dropFirst("content-length:".count)
                        .trimmingCharacters(in: .whitespaces)),
                      length >= 0, length <= 253952 else {
                    throw WiFiControlError.invalidResponse
                }
                let bodyStart = split.upperBound
                if received.count - bodyStart >= length {
                    return (code, Data(received[bodyStart..<(bodyStart + length)]))
                }
            } else if received.count > 8192 {
                throw WiFiControlError.invalidResponse
            }
            let result = ReceiveResult()
            let signal = DispatchSemaphore(value: 0)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
                result.set(data, more: error == nil && !complete); signal.signal()
            }
            guard signal.wait(timeout: deadline) == .success else { throw WiFiControlError.timedOut }
            let (data, more) = result.value
            if let data, !data.isEmpty {
                received.append(data)
            } else {
                throw WiFiControlError.invalidResponse
            }
            if !more && received.range(of: delimiter) == nil { throw WiFiControlError.invalidResponse }
        }
        throw WiFiControlError.invalidResponse
    }

    static func connect(endpoint: NWEndpoint, credentials: ShizukuWiFiCredentials) -> Int32? {
        guard let connection = try? openConnection(endpoint: endpoint, credentials: credentials) else { return nil }
        var sockets: [Int32] = [-1, -1]
        guard sockets.withUnsafeMutableBufferPointer({ Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, $0.baseAddress!) }) == 0 else {
            connection.cancel(); return nil
        }
        for socket in sockets {
            var noSigPipe: Int32 = 1
            _ = setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 6, tv_usec: 0)
            _ = setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(sockets[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let relay = ShizukuTLSRelay(connection: connection, fd: sockets[1])
        relay.start()
        return sockets[0]
    }

    private var isStopped: Bool { gate.lock(); defer { gate.unlock() }; return stopped }
    private func stop() {
        gate.lock()
        guard !stopped else { gate.unlock(); return }
        stopped = true
        gate.unlock()
        _ = Darwin.shutdown(fd, Int32(SHUT_RDWR))
        connection.cancel()
    }
    private func start() {
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { stop(); group.leave() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !isStopped {
                let count = buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress!, $0.count, 0) }
                guard count > 0 else { break }
                let semaphore = DispatchSemaphore(value: 0)
                let result = RelayResult()
                connection.send(content: Data(buffer.prefix(count)), completion: .contentProcessed { error in
                    result.set(error == nil); semaphore.signal()
                })
                guard semaphore.wait(timeout: .now() + 6) == .success, result.value else { break }
            }
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { stop(); group.leave() }
            while !isStopped {
                let semaphore = DispatchSemaphore(value: 0)
                let result = ReceiveResult()
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                    result.set(data, more: error == nil && !complete)
                    semaphore.signal()
                }
                guard semaphore.wait(timeout: .now() + 7) == .success, !isStopped else { break }
                let (data, more) = result.value
                if let data, !data.isEmpty, !writeLocal(data) { break }
                if !more { break }
            }
        }
        group.notify(queue: .global(qos: .utility)) { [self] in _ = Darwin.close(fd) }
    }
    private func writeLocal(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                guard n > 0 else { return false }; offset += n
            }
            return true
        }
    }
    private final class ReceiveResult {
        private let lock = NSLock()
        private var bytes: Data?
        private var more = false
        func set(_ data: Data?, more: Bool) { lock.lock(); bytes = data; self.more = more; lock.unlock() }
        var value: (Data?, Bool) { lock.lock(); defer { lock.unlock() }; return (bytes, more) }
    }
    private final class RelayResult {
        private let lock = NSLock()
        private var ok = false
        func set(_ value: Bool) { lock.lock(); ok = value; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return ok }
    }
}
#endif
