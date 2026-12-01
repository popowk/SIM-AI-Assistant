import Foundation

/// Only accept names from the fixed repository's uploaded assets, never
/// arbitrary download URLs returned by the release API.
public struct UpdateReleaseCatalog: Decodable {
    private struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
    }
    private let assets: [Asset]
    public struct Candidate: Equatable {
        public let name: String
        public let build: Int
    }
    public var latestManifest: Candidate? {
        let prefix = "SIMAI-update-build-"
        let suffix = ".json"
        return assets.compactMap { asset -> Candidate? in
            guard asset.state == "uploaded", (1...262144).contains(asset.size),
                  asset.name.hasPrefix(prefix), asset.name.hasSuffix(suffix) else { return nil }
            let number = String(asset.name.dropFirst(prefix.count).dropLast(suffix.count))
            guard let build = Int(number), (1...1_000_000).contains(build),
                  number == String(build) else { return nil }
            return Candidate(name: asset.name, build: build)
        }.max { $0.build < $1.build }
    }
}
