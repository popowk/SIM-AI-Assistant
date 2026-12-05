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

public enum DownloadSource: String, CaseIterable, Sendable {
    case official, domestic

    public var label: String { self == .domestic ? "国内代理" : "官方源" }
    public static let preferenceKey = "SIMAI_DOWNLOAD_SOURCE"
    public static let officialReleasePage = URL(string: "https://github.com/popowk/SIM-AI-Assistant/releases/tag/dev-latest")!
    public static let domesticReleasePage = URL(string: "https://git.wksite.cn/popowk/SIM-AI-Assistant/releases/tag/dev-latest")!
    public var releasePage: URL { self == .domestic ? Self.domesticReleasePage : Self.officialReleasePage }
    public static let officialAssetBase = URL(string: "https://github.com/popowk/SIM-AI-Assistant/releases/download/dev-latest/")!
    public static let domesticAssetBase = URL(string: "https://git.wksite.cn/popowk/SIM-AI-Assistant/releases/download/dev-latest/")!
    public var assetBases: [URL] {
        self == .domestic ? [Self.domesticAssetBase, Self.officialAssetBase] : [Self.officialAssetBase]
    }
    public var modelHosts: [String] {
        self == .domestic ? ["hf-mirror.com", "huggingface.co"] : ["huggingface.co"]
    }
    public func modelBases(revision: String) -> [URL] {
        modelHosts.compactMap { URL(string: "https://" + $0 + "/csukuangfj/sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23/resolve/" + revision) }
    }
}
