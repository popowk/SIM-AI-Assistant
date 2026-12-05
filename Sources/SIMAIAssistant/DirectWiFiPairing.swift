#if os(macOS)
import Foundation
import CryptoKit
import Security
import SIMAICore

struct DirectWiFiPairing {
    let transport: ShizukuWiFiTransport
    let nonce: String
    let pin: String

    init?(candidate: WiFiDiscoveryCandidate) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess,
              let placeholder = ShizukuWiFiCredentials(code: candidate.pin + ":" + String(repeating: "0", count: 64)),
              let transport = ShizukuWiFiTransport(host: candidate.host, credentials: placeholder) else { return nil }
        self.transport = transport
        self.pin = candidate.pin
        self.nonce = bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func request(_ action: String, fields: [String: String]) async throws -> (Int, Data) {
        let data = try JSONEncoder().encode(fields)
        return try await transport.request("/pair/" + action, method: "POST", jsonBody: data)
    }

    func begin() async throws -> (String, String) {
        let (status, data) = try await request("start", fields: [
            "commit": Self.hash("SIMAI-pair-commit-v1:" + pin + ":" + nonce)
        ])
        guard status == 200,
              let body = try? JSONDecoder().decode([String: String].self, from: data),
              let serverNonce = body["serverNonce"],
              serverNonce.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw WiFiControlError.invalidResponse
        }
        let (revealStatus, _) = try await request("reveal", fields: ["nonce": nonce, "serverNonce": serverNonce])
        guard revealStatus == 200 else { throw WiFiControlError.invalidResponse }
        let code = String(Self.hash("SIMAI-pair-code-v1:" + pin + ":" + nonce + ":" + serverNonce).prefix(8)).uppercased()
        return (serverNonce, code)
    }

    func claim(serverNonce: String) async throws -> ShizukuWiFiCredentials? {
        let (status, data) = try await request("claim", fields: ["nonce": nonce, "serverNonce": serverNonce])
        if status == 202 { return nil }
        guard status == 200,
              let body = try? JSONDecoder().decode([String: String].self, from: data),
              let token = body["token"], let credential = ShizukuWiFiCredentials(code: pin + ":" + token),
              let verified = ShizukuWiFiTransport(host: transport.host, credentials: credential) else {
            throw WiFiControlError.invalidResponse
        }
        let (ping, _) = try await verified.request("/ping")
        guard ping == 200 else { throw WiFiControlError.invalidResponse }
        return credential
    }
}
#endif
