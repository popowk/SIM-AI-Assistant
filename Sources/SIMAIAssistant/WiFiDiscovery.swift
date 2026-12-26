import Foundation
import Network
import SIMAICore

/// Bonjour is only an address hint. A candidate becomes trusted exclusively
/// after the existing pinned TLS certificate and bearer secret are verified.
@MainActor
final class BonjourWiFiScanner: ObservableObject {
    @Published private(set) var candidates: [WiFiDiscoveryCandidate] = []
    // A service can resolve over a different local interface or address family
    // even when its advertised IPv4 address is stale or unreachable.
    private var services: [WiFiDiscoveryCandidate: NWEndpoint] = [:]

    func service(host: String, trustedPin: String) -> NWEndpoint? {
        guard let key = WiFiDiscoveryCandidate(host: host, pin: trustedPin) else { return nil }
        return services[key]
    }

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
            let discovered = results.compactMap { result -> (WiFiDiscoveryCandidate, NWEndpoint)? in
                guard case .bonjour(let txt) = result.metadata,
                      let ip = txt.dictionary["ipv4"], let pin = txt.dictionary["pin"],
                      let candidate = WiFiDiscoveryCandidate(host: ip, pin: pin) else { return nil }
                return (candidate, result.endpoint)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.services.removeAll(keepingCapacity: true)
                for (candidate, endpoint) in discovered {
                    if case let .service(_, type, domain, _) = endpoint,
                       ["_simai._tcp", "_simai._tcp."].contains(type.lowercased()),
                       ["local", "local."].contains(domain.lowercased()) {
                        self.services[candidate] = endpoint
                    }
                }
                let updated = Array(Set(discovered.map { $0.0 })).sorted { $0.host < $1.host }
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
                    self.services.removeAll()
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
    func refreshWhileDisconnected(networkRestored: Bool, servicePending: Bool) {
        let elapsed = ProcessInfo.processInfo.systemUptime - lastStartedAt
        guard WirelessRecovery.refreshDue(elapsed: elapsed, browserMissing: browser == nil,
                                          pathChanged: networkRestored, servicePending: servicePending) else { return }
        invalidate()
        start()
    }

    private func invalidate() {
        generation = UUID()
        browser?.cancel()
        browser = nil
        services.removeAll()
        if !candidates.isEmpty { candidates = [] }
    }

    deinit { browser?.cancel() }
}
