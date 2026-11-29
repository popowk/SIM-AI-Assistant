import XCTest
@testable import SIMAICore
final class AndroidDiagnosticReportTests: XCTestCase {
    func testAllowedPhoneLogsOnly() {
        let ok = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SCREEN_OFF","detail":"interactive=false idle=true"}"#
        let bad = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SCREEN_OFF","detail":"phone=12345678901"}"#
        XCTAssertEqual(AndroidDiagnosticEntry.parse(ok + "\n" + bad).count, 1)
        XCTAssertEqual(AndroidDiagnosticReport.extractFields("mWakefulness=Asleep\nmBatteryLevel=80\naccount=secret", keys: ["mWakefulness","mBatteryLevel"]), ["mWakefulness":"Asleep","mBatteryLevel":"80"])
    }
    func testWirelessDiagnosticsAllowlistedWithoutSecrets() {
        let status = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"WIFI_TLS_STATUS","detail":"enabled=true shizuku=true listening=true audio=false trust=true stage=LISTENING"}"#
        let failure = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"WIFI_TLS_CLIENT_FAILURE","detail":"error=SSLHandshakeException tlsReason=SIGNATURE"}"#
        let probe = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SHIZUKU_AUDIO_PROBE","detail":"result=7 stage=UPLINK_API"}"#
        let bad = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"WIFI_TLS_STATUS","detail":"token=secret"}"#
        XCTAssertEqual(AndroidDiagnosticEntry.parse([status, failure, probe, bad].joined(separator: "\n")).count, 3)
    }
    func testWakeErrors() {
        XCTAssertEqual(AndroidWakeResult.classify(exit: 0, output: "Starting service: Intent {}\nError: Permission Denial"), "PHONE_MONITOR_WAKE_PERMISSION_DENIED")
        XCTAssertEqual(AndroidWakeResult.classify(exit: 0, output: "Starting service: Intent {}"), "PHONE_MONITOR_WAKE_REQUESTED")
        XCTAssertEqual(AndroidWakeResult.classify(exit: 1, output: "ForegroundServiceStartNotAllowedException"), "PHONE_MONITOR_WAKE_BACKGROUND_RESTRICTED")
    }
}
