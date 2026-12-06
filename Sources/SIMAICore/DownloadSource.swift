import Foundation

/// Only fixed, explicitly selected endpoints. Release metadata stays on GitHub;
/// mirror payloads must match the authoritative manifest before use.
/// Per-operation preference, not a persistent settings change. After a
/// verified fallback, try that endpoint first for subsequent files.
public struct DownloadAttemptOrder: Sendable {
    public private(set) var endpoints: [URL]
    public init(_ endpoints: [URL]) { self.endpoints = endpoints }
    public mutating func verified(_ endpoint: URL) {
        guard let index = endpoints.firstIndex(of: endpoint), index > 0 else { return }
        endpoints.remove(at: index)
        endpoints.insert(endpoint, at: 0)
    }
}

public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable, testing
    public static let preferenceKey = "SIMAI_UPDATE_CHANNEL"
    public static func selected(_ value: String?) -> Self { value.flatMap(Self.init(rawValue:)) ?? .stable }
    public var tag: String { self == .stable ? "stable-latest" : "dev-latest" }
    public var label: String { self == .stable ? "正式版" : "测试版" }
    public var catalogURL: URL {
        URL(string: "https://api.github.com/repos/popowk/SIM-AI-Assistant/releases/tags/" + tag)!
    }
}

public enum DownloadSource: String, CaseIterable, Sendable {
    case official, domestic

    public var label: String { self == .domestic ? "国内代理" : "官方源" }
    public static let preferenceKey = "SIMAI_DOWNLOAD_SOURCE"
    private var host: String { self == .domestic ? "git.wksite.cn" : "github.com" }
    public func releasePage(channel: UpdateChannel = .stable) -> URL {
        URL(string: "https://" + host + "/popowk/SIM-AI-Assistant/releases/tag/" + channel.tag)!
    }
    public func assetBase(channel: UpdateChannel = .stable) -> URL {
        URL(string: "https://" + host + "/popowk/SIM-AI-Assistant/releases/download/" + channel.tag + "/")!
    }
    public func assetBases(channel: UpdateChannel = .stable) -> [URL] {
        self == .domestic ? [assetBase(channel: channel), DownloadSource.official.assetBase(channel: channel)] :
            [assetBase(channel: channel)]
    }
    public var modelHosts: [String] {
        self == .domestic ? ["hf-mirror.com", "huggingface.co"] : ["huggingface.co"]
    }
    public func modelBases(revision: String) -> [URL] {
        modelHosts.compactMap { URL(string: "https://" + $0 + "/csukuangfj/sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23/resolve/" + revision) }
    }
}
