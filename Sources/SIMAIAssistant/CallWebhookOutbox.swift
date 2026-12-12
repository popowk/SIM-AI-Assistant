#if os(macOS)
import Foundation
import CryptoKit
import SIMAICore

/// Authorized transcripts only, never credentials. A durable "sending"
/// marker is written before network I/O; an interrupted or ambiguous POST
/// is held instead of silently retried. This is not server-side exactly-once.
actor CallWebhookOutbox {
    static let shared = CallWebhookOutbox()
    private struct Item: Codable {
        let id: String
        var text: String
        let destination: String
        let created: Date
        var nextAttempt: Date
        var attempts: Int
        // Old queued files lack this field and remain readable.
        var deliveryState: String? = nil
    }
    private var busy = false
    private let fm = FileManager.default
    private var directory: URL {
        LocalCallCapture.directory.deletingLastPathComponent()
            .appendingPathComponent("CallWebhookOutbox", isDirectory: true)
    }
    private func destination(_ settings: WebhookSettings) -> String {
        SHA256.hash(data: Data(settings.webhook.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    private func file(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }
    private func load(_ url: URL) -> Item? {
        guard BoundedLocalFile.isRealDirectory(directory),
              let data = BoundedLocalFile.read(url, limit: 131_072), !data.isEmpty,
              let item = try? JSONDecoder().decode(Item.self, from: data),
              UUID(uuidString: item.id) != nil, url.lastPathComponent == item.id + ".json",
              item.attempts >= 0, item.attempts <= 1000 else { return nil }
        return item
    }
    private func files() -> [URL] {
        BoundedLocalFile.regularFiles(in: directory, pathExtension: "json")
    }
    private func save(_ item: Item) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = file(item.id)
        try JSONEncoder().encode(item).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    private func status(_ item: Item) -> String {
        switch item.deliveryState {
        case "confirmed": return "Webhook文字发送成功"
        case "sending", "uncertain": return "Webhook送达未确认；为避免重复推送已暂停重试"
        default: return "Webhook消息已进入本地重试队列"
        }
    }
    func enqueue(id: String, text: String, settings: WebhookSettings) async -> String {
        guard UUID(uuidString: id) != nil, WebhookSettings.validWebhook(settings.webhook) else {
            return "Webhook配置无效，未发送"
        }
        let url = file(id)
        // Refuse a redirected queue before inspecting any existing record.
        if fm.fileExists(atPath: directory.path), !BoundedLocalFile.isRealDirectory(directory) {
            return "Webhook待发送目录不安全，未发送"
        }
        // Duplicate finalization must not replace a previous send marker or
        // reset its attempts, even while the actor awaits network I/O.
        if fm.fileExists(atPath: url.path) {
            guard let existing = load(url) else { return "Webhook消息状态无法确认，未重复发送" }
            return status(existing)
        }
        guard files().count < 256 else { return "Webhook待发送队列已满，未重复发送；请检查连接" }
        let item = Item(id: id, text: String(text.prefix(12000)), destination: destination(settings),
                        created: Date(), nextAttempt: Date(), attempts: 0)
        do { try save(item) }
        catch { return "Webhook待发送消息无法保存，请检查本机存储" }
        _ = await drain(settings: settings)
        return load(url).map(status) ?? "Webhook消息状态无法确认，请检查Webhook"
    }
    /// Check local files before accessing the Keychain. No saved credentials
    /// are read on an empty-queue maintenance tick.
    func drainSavedSettings() async -> (confirmed: Int, uncertain: Int, retried: Int) {
        guard !busy else { return (0, 0, 0) }
        let urls = files()
        guard !urls.isEmpty, let settings = WebhookStore.load() else { return (0, 0, 0) }
        return await drain(settings: settings, urls: urls)
    }

    @discardableResult
    private func drain(settings: WebhookSettings, urls: [URL]? = nil) async -> (confirmed: Int, uncertain: Int, retried: Int) {
        guard !busy, WebhookSettings.validWebhook(settings.webhook) else { return (0, 0, 0) }
        busy = true
        defer { busy = false }
        var confirmed = 0, uncertain = 0, retried = 0, sends = 0
        let now = Date()
        let destinationID = destination(settings)
        let items = (urls ?? files()).compactMap { url -> Item? in
            guard let item = load(url) else { return nil }
            if now.timeIntervalSince(item.created) >= 86400 {
                try? fm.removeItem(at: url)
                return nil
            }
            return item
        }.sorted { $0.created < $1.created }
        for var item in items {
            if item.deliveryState == "sending" {
                item.deliveryState = "uncertain"
                item.text = ""
                try? save(item)
                uncertain += 1
                continue
            }
            guard sends < 4, CallWebhookRetryPolicy.mayAttempt(state: item.deliveryState,
                  attempts: item.attempts), item.destination == destinationID,
                  item.nextAttempt <= Date() else { continue }
            // Never redirect an old transcript to a different robot.
            guard let current = WebhookStore.load(),
                  destination(current) == item.destination else { continue }
            item.attempts += 1
            item.nextAttempt = Date().addingTimeInterval(CallWebhookRetryPolicy.delay(after: item.attempts))
            item.deliveryState = "sending"
            do { try save(item) } catch { continue }
            sends += 1
            switch await LocalCallCapture.sendWebhookOnce(item.text, settings: current) {
            case .confirmed:
                item.deliveryState = "confirmed"; item.text = ""; confirmed += 1
            case .uncertain:
                item.deliveryState = "uncertain"; item.text = ""; uncertain += 1
            case .retryable:
                item.deliveryState = "pending"; retried += 1
            }
            // If this write fails, the previous durable "sending" marker
            // still prevents automatic duplicate submission.
            try? save(item)
        }
        return (confirmed, uncertain, retried)
    }
}
#endif
