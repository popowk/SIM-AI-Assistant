import XCTest
@testable import SIMAICore

final class WirelessPollTests: XCTestCase {
    func testTimeoutConsumesRetryIntervalButAuthStillWaits() {
        XCTAssertEqual(BridgeRetryPolicy.statusTimeout, 5)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 15, failures: 9, rejected: false), 15)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 10.1, failures: 1, rejected: false), 11)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 12, failures: 9, rejected: false), 15)
        XCTAssertEqual(BridgeRetryPolicy.nextWirelessPoll(start: 10, now: 15, failures: 9, rejected: true), 30)
    }

    func testThreeMinuteBlackoutDoesNotStackRetryDelays() {
        var now: TimeInterval = 0
        var attempts = 0
        while now < 180 && attempts < 200 {
            attempts += 1
            now = BridgeRetryPolicy.nextWirelessPoll(start: now,
                now: now + BridgeRetryPolicy.statusTimeout, failures: attempts, rejected: false)
        }
        XCTAssertEqual(attempts, 36)
        XCTAssertEqual(now, 180)
    }
}

extension WirelessPollTests {
    func testAuthCooldownSurvivesNetworkChanges() {
        var outage = WirelessRecovery()
        var path = NetworkRecoverySignal()
        path.observe(available: false)
        outage.failed(at: 10, reason: "WIFI_AUTH_REJECTED", stage: "HTTP", rejectedUntil: 25)
        path.observe(available: true)
        XCTAssertFalse(path.takeIfReady(eligible: outage.canProbe(at: 24.99)))
        XCTAssertTrue(path.takeIfReady(eligible: outage.canProbe(at: 25)))
        XCTAssertFalse(path.takeIfReady(eligible: true))
    }

    func testOneRecoverySummaryAcrossFailures() {
        var outage = WirelessRecovery()
        outage.failed(at: 10, reason: "timedOut", stage: "CONNECT_TLS")
        outage.failed(at: 180, reason: "invalidResponse", stage: "RECEIVE")
        XCTAssertEqual(outage.recovered(at: 223), [
            "sinceFirstFailureMs": "213000", "lastFailure": "invalidResponse", "lastStage": "RECEIVE"
        ])
        XCTAssertTrue(outage.recovered(at: 225).isEmpty)
        outage.failed(at: 300, reason: "timedOut", stage: "SEND")
        XCTAssertEqual(outage.diagnosticFields(at: 301)["sinceFirstFailureMs"], "1000")
    }

    func testWirelessDiagnosticRowsSurviveFiltering() {
        func parsed(_ event: String, _ detail: String) -> Int {
            let line = #"{"wallMs":1000000,"elapsedMs":50000,"uptimeMs":49000,"event":"\#(event)","detail":"\#(detail)"}"#
            return AndroidDiagnosticEntry.parse(line).count
        }
        XCTAssertEqual(parsed("WIFI_TLS_ACCEPT_RETRY", "error=SocketException"), 1)
        XCTAssertEqual(parsed("WIFI_TLS_CAPACITY", "stage=BUSY"), 1)
        XCTAssertEqual(parsed("WIFI_STATUS_REPLY_GAP", "waitedMs=15000"), 1)
        XCTAssertEqual(parsed("WIFI_TLS_CLIENT_FAILURE", "stage=HANDSHAKE error=SSLException tlsReason=CLOSED"), 1)
        XCTAssertEqual(parsed("WIFI_STATUS_REPLY_GAP", "waitedMs=50001"), 0)
        XCTAssertEqual(parsed("WIFI_STATUS_REPLY_GAP", "waitedMs=123"), 0)
        XCTAssertEqual(parsed("WIFI_TLS_CAPACITY", "stage=FREE"), 0)
        XCTAssertEqual(parsed("WIFI_TLS_ACCEPT_RETRY", "error=IOException host=127.0.0.1"), 0)
    }
}

extension WirelessPollTests {
    func testLongOutageAlternatesMatchingBonjourAndDirectStatusProbes() {
        var recovery = WirelessRecovery()
        var serviceAttempts = 0
        for failure in 0..<13_369 {
            let now = Double(failure) * 5
            let viaService = recovery.useService(available: true, at: now)
            XCTAssertEqual(viaService, failure % 2 == 1)
            XCTAssertFalse(recovery.useService(available: false, at: now))
            if viaService { serviceAttempts += 1 }
            recovery.failed(at: now, reason: "timedOut", stage: "CONNECT_TLS", usedService: viaService)
        }
        XCTAssertEqual(serviceAttempts, 6_684)
        XCTAssertEqual(recovery.recovered(at: 77_567)["sinceFirstFailureMs"], "77567000")
        XCTAssertFalse(recovery.useService(available: true, at: 77_568))
    }

    func testServiceProbeDoesNotOverrideIdentityOrAuthenticationErrors() {
        var recovery = WirelessRecovery()
        for error in ["certificateMismatch", "invalidResponse", "WIFI_AUTH_REJECTED", "HTTP_OR_SNAPSHOT"] {
            recovery.failed(at: 2, reason: error, stage: "REQUEST")
            XCTAssertFalse(recovery.useService(available: true, at: 100))
        }
        recovery.failed(at: 3, reason: "timedOut", stage: "RECEIVE")
        XCTAssertTrue(recovery.useService(available: true, at: 4))
        recovery.failed(at: 5, reason: "WIFI_AUTH_REJECTED", stage: "HTTP", rejectedUntil: 20)
        XCTAssertFalse(recovery.canProbe(at: 19))
        XCTAssertFalse(recovery.useService(available: true, at: 21))
    }

    func testWatchdogExportAllowsOnlyKnownActions() {
        for stage in ["LOCAL_OK", "NO_LAN", "RETRY", "REBIND", "PRIVATE"] {
            let line = #"{"wallMs":1000000,"elapsedMs":50000,"uptimeMs":49000,"event":"WIFI_LISTENER_CHECK","detail":"stage=\#(stage)"}"#
            XCTAssertEqual(AndroidDiagnosticEntry.parse(line).count, stage == "PRIVATE" ? 0 : 1)
        }
    }
}

extension WirelessPollTests {
    func testStaleAddressesCannotStarveDiscovery() throws {
        let pin = String(repeating: "a", count: 64)
        let hints = try ["192.168.1.10", "192.168.1.11"].map {
            try XCTUnwrap(WiFiDiscoveryCandidate(host: $0, pin: pin))
        }
        var current = hints[0].host
        var lastRefresh = 0.0
        var refreshes = [Int]()
        for second in stride(from: 5, through: 120, by: 5) {
            let next = try XCTUnwrap(WiFiDiscoveryCandidate.nextHost(
                trustedPin: pin, current: current, failed: true, candidates: hints))
            XCTAssertNotEqual(next, current)
            current = next
            if WirelessRecovery.refreshDue(elapsed: Double(second) - lastRefresh,
                                          browserMissing: false, pathChanged: false, servicePending: false) {
                refreshes.append(second)
                lastRefresh = Double(second)
            }
        }
        XCTAssertEqual(refreshes, [20, 40, 60, 80, 100, 120])
        XCTAssertFalse(WirelessRecovery.refreshDue(elapsed: 20, browserMissing: false, pathChanged: true, servicePending: true))
        XCTAssertTrue(WirelessRecovery.refreshDue(elapsed: 5, browserMissing: false, pathChanged: true, servicePending: false))
        XCTAssertFalse(WirelessRecovery.refreshDue(elapsed: 4, browserMissing: true, pathChanged: false, servicePending: false))
    }
}
