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
    func testUpdatePreparationStagesWithoutSensitiveData() {
        let wake = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"WIFI_APK_UPDATE","detail":"stage=SYSTEM_DISMISS_REQUEST exit=0"}"#
        let callback = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"UPDATE_KEYGUARD","detail":"stage=DISMISS_ERROR"}"#
        let invalid = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"UPDATE_KEYGUARD","detail":"token=secret"}"#
        XCTAssertEqual(AndroidDiagnosticEntry.parse([wake, callback, invalid].joined(separator: "\n")).count, 2)
    }
    func testUpgradePermissionAndRecoveryEvents() {
        let grant = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SEND_SMS_PERMISSION","detail":"granted=false"}"#
        let recovery = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"APK_REPLACED","detail":"activity=START_REQUESTED"}"#
        let result = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"WIFI_APK_UPDATE_RESULT","detail":"result=INSTALL_FAILED"}"#
        let invalid = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SEND_SMS_PERMISSION","detail":"granted=secret"}"#
        XCTAssertEqual(AndroidDiagnosticEntry.parse([grant,recovery,result,invalid].joined(separator: "\n")).count, 3)
    }
    func testWakeErrors() {
        XCTAssertEqual(AndroidWakeResult.classify(exit: 0, output: "Starting service: Intent {}\nError: Permission Denial"), "PHONE_MONITOR_WAKE_PERMISSION_DENIED")
        XCTAssertEqual(AndroidWakeResult.classify(exit: 0, output: "Starting service: Intent {}"), "PHONE_MONITOR_WAKE_REQUESTED")
        XCTAssertEqual(AndroidWakeResult.classify(exit: 1, output: "ForegroundServiceStartNotAllowedException"), "PHONE_MONITOR_WAKE_BACKGROUND_RESTRICTED")
    }
}

extension AndroidDiagnosticReportTests {
    func testWirelessReportRejectsUnexpectedFieldsAndKeepsBindTiming() throws {
        let ok = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SHIZUKU_AUDIO_BIND","detail":"stage=TIMEOUT serviceVersion=40 waitedMs=30000"}"#
        let bad = #"{"wallMs":1000000,"elapsedMs":1000,"uptimeMs":900,"event":"SHIZUKU_AUDIO_BIND","detail":"token=secret"}"#
        let data = try JSONSerialization.data(withJSONObject: ["schema": 1, "previous": "", "current": ok + "\n" + bad])
        let report = AndroidDiagnosticReport.parseWireless(data)
        XCTAssertEqual(report.collection["status"], "WIFI_AUTHORIZED")
        XCTAssertEqual(report.events.count, 1)
        XCTAssertEqual(report.events.first?.detail, "stage=TIMEOUT serviceVersion=40 waitedMs=30000")
        XCTAssertEqual(AndroidDiagnosticReport.parseWireless(Data("{}".utf8)).collection["status"], "WIFI_DIAGNOSTICS_INVALID_RESPONSE")
    }
}
