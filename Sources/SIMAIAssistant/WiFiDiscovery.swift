import Foundation
import Network
import SIMAICore

/// Bonjour is only an address hint. A candidate becomes trusted exclusively
/// after the existing pinned TLS certificate and bearer secret are verified.
@MainActor
final class BonjourWiFiScanner: ObservableObject {
    @Published private(set) var candidates: [WiFiDiscoveryCandidate] = []
    private var browser: NWBrowser?
    private var generation = UUID()
    private var lastStartedAt: TimeInterval = -.infinity

    init() { start() }

    func start() {
        guard browser == nil else { return }
        lastStartedAt = ProcessInfo.processInfo.systemUptime
        let token = UUID()
        generation = token
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_simai._tcp", domain: "local."), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let candidates = results.compactMap { result -> WiFiDiscoveryCandidate? in
                guard case .bonjour(let txt) = result.metadata,
                      let ip = txt.dictionary["ipv4"], let pin = txt.dictionary["pin"] else { return nil }
                return WiFiDiscoveryCandidate(host: ip, pin: pin)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                let updated = Array(Set(candidates)).sorted { $0.host < $1.host }
                if self.candidates != updated { self.candidates = updated }
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                switch state {
                case .failed, .cancelled:
                    self.invalidate()
                case .waiting:
                    if !self.candidates.isEmpty { self.candidates = [] }
                default: break
                }
            }
        }
        browser = b
        b.start(queue: .main)
    }

    /// Only called while disconnected. Recover a dead browser or stale
    /// discovery cache even when macOS never reports a terminal failure.
    func refreshWhileDisconnected(networkRestored: Bool = false) {
        let elapsed = ProcessInfo.processInfo.systemUptime - lastStartedAt
        guard elapsed >= (browser == nil || networkRestored ? 5 : 20) else { return }
        invalidate()
        start()
    }

    private func invalidate() {
        generation = UUID()
        browser?.cancel()
        browser = nil
        if !candidates.isEmpty { candidates = [] }
    }

    deinit { browser?.cancel() }
}
