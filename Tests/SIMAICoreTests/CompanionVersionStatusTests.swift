import XCTest
@testable import SIMAICore

final class CompanionVersionStatusTests: XCTestCase {
    func testCompareBuildNotVersionString() {
        let old = CompanionVersionStatus(name: "0.3.99", code: 53)
        let current = CompanionVersionStatus(name: "0.3.49", code: 54)
        let newer = CompanionVersionStatus(name: "0.3.1", code: 55)
        XCTAssertEqual(CompanionVersionStatus.action(installed: old, absent: false, bundledCode: 54), .update)
        XCTAssertEqual(CompanionVersionStatus.action(installed: current, absent: false, bundledCode: 54), .current)
        XCTAssertEqual(CompanionVersionStatus.action(installed: newer, absent: false, bundledCode: 54), .newer)
        XCTAssertEqual(CompanionVersionStatus.parseLabel("v0.3.49 (Build 54)"), current)
    }

    func testUnknownIsNotAbsent() {
        XCTAssertNil(CompanionVersionStatus.parseLabel("版本未确认"))
        XCTAssertNil(CompanionVersionStatus.parseLabel("v0.3.49 (Build ?)"))
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: false, bundledCode: 54), .unknown)
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: true, bundledCode: 54), .install)
        XCTAssertEqual(CompanionVersionStatus.action(installed: nil, absent: true, bundledCode: nil), .unknown)
    }

    func testCallAndUpdateMutualExclusion() {
        for state in ["RINGING", "OFFHOOK"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: state, audioActive: false, audioStarting: false, answering: false, installing: false, updating: false))
        }
        XCTAssertTrue(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: false, updating: true))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: true, answering: false, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: true, installing: false, updating: false))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsCallSensitiveOperation(state: "IDLE", audioActive: false, audioStarting: false, answering: false, installing: true, updating: false))
    }

    func testReplacementRequiresPostPreparationObservation() {
        let prepared = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(ReceptionMaintenancePolicy.hasPostPreparationObservation(nil, preparedAt: prepared))
        XCTAssertFalse(ReceptionMaintenancePolicy.hasPostPreparationObservation(prepared.addingTimeInterval(-1), preparedAt: prepared))
        XCTAssertTrue(ReceptionMaintenancePolicy.hasPostPreparationObservation(prepared, preparedAt: prepared))
        XCTAssertTrue(ReceptionMaintenancePolicy.hasPostPreparationObservation(prepared.addingTimeInterval(20), preparedAt: prepared))
    }

    func testReplacementRequiresFreshIdleDuringMonitoring() {
        XCTAssertTrue(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: 1))
        for state in ["RINGING", "OFFHOOK", "未连接"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: state, connected: true, snapshotAge: 1))
        }
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: 4))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: false, snapshotAge: 1))
        XCTAssertFalse(ReceptionMaintenancePolicy.permitsReplacement(monitoring: true, state: "IDLE", connected: true, snapshotAge: nil))
    }

    func testManualOfflineMacUpdateDoesNotRequirePhoneHeartbeat() {
        let prepared = Date(timeIntervalSince1970: 100)
        for state in ["未连接", "IDLE"] {
            XCTAssertTrue(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: state, connected: false, snapshotAge: nil,
                observation: nil, preparedAt: prepared, userInitiated: true))
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: state, connected: false, snapshotAge: nil,
                observation: nil, preparedAt: prepared, userInitiated: false))
        }
        for state in ["RINGING", "OFFHOOK"] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: state, connected: false, snapshotAge: nil,
                observation: nil, preparedAt: prepared, userInitiated: true))
        }
    }

    func testManualUpdateRechecksFreshIdleIfPhoneReconnects() {
        let prepared = Date(timeIntervalSince1970: 100)
        for manual in [true, false] {
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: "IDLE", connected: true, snapshotAge: 1,
                observation: prepared.addingTimeInterval(-1), preparedAt: prepared, userInitiated: manual))
            XCTAssertFalse(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: "IDLE", connected: true, snapshotAge: 4,
                observation: prepared, preparedAt: prepared, userInitiated: manual))
            XCTAssertTrue(ReceptionMaintenancePolicy.permitsPreparedReplacement(
                monitoring: true, state: "IDLE", connected: true, snapshotAge: 1,
                observation: prepared, preparedAt: prepared, userInitiated: manual))
        }
    }

    func testADBPermissionFilterIncludesAllParsedPermissionNames() {
        let filter = CompanionPermissions.adbPermissionFilter
        for name in ["READ_PHONE_STATE", "ANSWER_PHONE_CALLS", "RECEIVE_SMS",
                     "POST_NOTIFICATIONS", "READ_CALL_LOG", "SEND_SMS"] {
            XCTAssertNotNil(("    android.permission." + name + ": granted=true")
                .range(of: filter, options: .regularExpression))
        }
        XCTAssertNotNil(" User 10: installed=true".range(of: filter, options: .regularExpression))
        XCTAssertNil(" android.permission.CAMERA: granted=true".range(of: filter, options: .regularExpression))
    }

    func testUSBPermissionInspectionUsesCurrentUserAndUnknown() {
        let dump = """
          User 0: installed=true
            android.permission.READ_PHONE_STATE: granted=true
            android.permission.ANSWER_PHONE_CALLS: granted=false
            android.permission.RECEIVE_SMS: granted=true
            android.permission.SEND_SMS: granted=false
            android.permission.READ_CALL_LOG: granted=false
          User 10: installed=true
            android.permission.READ_PHONE_STATE: granted=false
            android.permission.ANSWER_PHONE_CALLS: granted=true
            android.permission.READ_CALL_LOG: granted=true
            android.permission.SEND_SMS: granted=true
        """
        let result = CompanionPermissions.fromADBDump(dump, user: 0, batteryExempt: true)
        XCTAssertEqual(result.phoneState, true)
        XCTAssertEqual(result.answerCalls, false)
        XCTAssertEqual(result.receiveSMS, true)
        XCTAssertEqual(result.sendSMS, false)
        XCTAssertTrue(result.summary(wifi: false).contains("发短信"))
        XCTAssertEqual(result.callerId, false)
        XCTAssertTrue(result.summary(wifi: false).contains("来电号码"))
        XCTAssertNil(result.notifications)
        XCTAssertEqual(result.batteryExempt, true)
        XCTAssertTrue(result.summary(wifi: false).contains("未满足：接听"))
        XCTAssertTrue(result.summary(wifi: false).contains("未知：通知"))
        XCTAssertFalse(result.summary(wifi: false).contains("Shizuku"))
    }

    func testWiFiPermissionFieldsRemainOptionalForOlderAPK() throws {
        let old = try JSONDecoder().decode(CompanionPermissions.self, from: Data("{}".utf8))
        XCTAssertNil(old.answerCalls)
        XCTAssertNil(old.callerId)
        XCTAssertNil(old.sendSMS)
        XCTAssertTrue(old.summary(wifi: true).contains("未知"))
        let partial = try JSONDecoder().decode(CompanionPermissions.self,
            from: Data(#"{"phoneState":true,"answerCalls":false,"shizukuAuthorized":true}"#.utf8))
        XCTAssertTrue(partial.summary(wifi: true).contains("未满足：接听"))
        XCTAssertTrue(partial.summary(wifi: true).contains("Shizuku 就绪"))
        XCTAssertNil(partial.receiveSMS)
        let complete = CompanionPermissions(phoneState: true, answerCalls: true, receiveSMS: true,
            notifications: true, batteryExempt: true, shizukuAuthorized: true, callerId: true, sendSMS: true)
        XCTAssertEqual(complete.summary(wifi: true), "权限检查：全部已确认")
    }

    func testUSBRequiresEveryReportedCallStateIdle() {
        XCTAssertTrue(ReceptionMaintenancePolicy.confirmedIdleRegistry(" mCallState=0\n mCallState=0"))
        XCTAssertFalse(ReceptionMaintenancePolicy.confirmedIdleRegistry("mCallState=0\nmCallState=1"))
        XCTAssertFalse(ReceptionMaintenancePolicy.confirmedIdleRegistry("mCallState=2"))
        XCTAssertFalse(ReceptionMaintenancePolicy.confirmedIdleRegistry(""))
        XCTAssertFalse(ReceptionMaintenancePolicy.confirmedIdleRegistry("Permission Denial"))
    }

    func testUSBPresenceNeverTreatsFailedListingAsAbsent() {
        XCTAssertEqual(CompanionInspectionPolicy.presence(packageList: "", commandSucceeded: false), .unknown)
        XCTAssertEqual(CompanionInspectionPolicy.presence(packageList: "\n", commandSucceeded: true), .absent)
        XCTAssertEqual(CompanionInspectionPolicy.presence(packageList: "package:com.popowk.simai.companion\n", commandSucceeded: true), .installed)
        XCTAssertEqual(CompanionInspectionPolicy.presence(packageList: "package:com.popowk.simai.companion.other", commandSucceeded: true), .unknown)
    }

    func testReinstallRequiresNewPackageUpdateTimestamp() throws {
        func inspection(_ time: Int) throws -> CompanionInspectionPolicy.WiFiInspection {
            let data = Data("""
                {"packageName":"com.popowk.simai.companion","versionName":"0.3.57","versionCode":62,"lastUpdateTime":\(time),"reinstallTestSupported":true}
                """.utf8)
            return try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: data))
        }
        XCTAssertFalse(CompanionInspectionPolicy.confirmsInstallation(try inspection(100), expectedCode: 62, previousUpdateTime: 100))
        XCTAssertTrue(CompanionInspectionPolicy.confirmsInstallation(try inspection(101), expectedCode: 62, previousUpdateTime: 100))
        XCTAssertFalse(CompanionInspectionPolicy.confirmsInstallation(try inspection(101), expectedCode: 63, previousUpdateTime: 100))
    }

    func testPendingWiFiInstallationVerificationIsBoundedAndTrustScoped() throws {
        let pending = CompanionInspectionPolicy.PendingVerification(expectedCode: 62,
            previousUpdateTime: 100, trustGeneration: 7, now: 10)
        XCTAssertTrue(pending.isActive(wifi: true, trustGeneration: 7, now: 129))
        XCTAssertFalse(pending.isActive(wifi: true, trustGeneration: 7, now: 130))
        XCTAssertFalse(pending.isActive(wifi: true, trustGeneration: 8, now: 20))
        XCTAssertFalse(pending.isActive(wifi: false, trustGeneration: 7, now: 20))
        XCTAssertFalse(pending.isActive(wifi: true, trustGeneration: 7, now: .nan))
        func observed(_ version: Int, _ timestamp: Int) throws -> CompanionInspectionPolicy.WiFiInspection {
            let data = Data("""
                {"packageName":"com.popowk.simai.companion","versionName":"0.3.57","versionCode":\(version),"lastUpdateTime":\(timestamp)}
                """.utf8)
            return try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: data))
        }
        XCTAssertFalse(pending.confirms(try observed(62, 100)))
        XCTAssertFalse(pending.confirms(try observed(63, 101)))
        XCTAssertTrue(pending.confirms(try observed(62, 101)))
    }

    func testManualInstallConfirmationIsOptionalAndExplicit() throws {
        let old = Data(#"{"packageName":"com.popowk.simai.companion","versionName":"0.3.60","versionCode":65}"#.utf8)
        let waiting = Data(#"{"packageName":"com.popowk.simai.companion","versionName":"0.3.61","versionCode":66,"manualInstallConfirmation":true}"#.utf8)
        XCTAssertFalse(try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: old)).manualInstallConfirmation)
        XCTAssertTrue(try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: waiting)).manualInstallConfirmation)
    }

    func testActualWiFiVersionResponseAndOlderEndpoint() throws {
        let older = Data(#"{"packageName":"com.popowk.simai.companion","versionName":"0.3.48","versionCode":53}"#.utf8)
        let current = Data(#"{"packageName":"com.popowk.simai.companion","versionName":"0.3.49","versionCode":54,"permissions":{"phoneState":true,"answerCalls":false}}"#.utf8)
        let bad = Data(#"{"packageName":"other","versionName":"0.3.49","versionCode":54}"#.utf8)
        XCTAssertNil(CompanionInspectionPolicy.decodeWiFi(status: 404, data: older))
        XCTAssertNil(CompanionInspectionPolicy.decodeWiFi(status: 200, data: bad))
        let prior = try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: older))
        XCTAssertNil(prior.permissions.phoneState)
        XCTAssertEqual(CompanionVersionStatus.action(installed: prior.version, absent: false, bundledCode: 54), .update)
        let installed = try XCTUnwrap(CompanionInspectionPolicy.decodeWiFi(status: 200, data: current))
        XCTAssertEqual(installed.permissions.phoneState, true)
        XCTAssertEqual(installed.permissions.answerCalls, false)
        XCTAssertEqual(CompanionVersionStatus.action(installed: installed.version, absent: false, bundledCode: 54), .current)
    }


    func testCompactPermissionWarningDistinguishesUnknownAndMissing() {
        XCTAssertFalse(CompanionPermissions().hasMissingPermission(wifi: true))
        XCTAssertTrue(CompanionPermissions(answerCalls: false).hasMissingPermission(wifi: false))
        XCTAssertTrue(CompanionPermissions(callerId: false).hasMissingPermission(wifi: true))
        XCTAssertTrue(CompanionPermissions(callerId: false).summary(wifi: true).contains("未满足：来电号码"))
        let shizuku = CompanionPermissions(shizukuAuthorized: false)
        XCTAssertFalse(shizuku.hasMissingPermission(wifi: false))
        XCTAssertTrue(shizuku.hasMissingPermission(wifi: true))
        XCTAssertTrue(shizuku.summary(wifi: true).contains("未满足：Shizuku 就绪"))
    }

}
