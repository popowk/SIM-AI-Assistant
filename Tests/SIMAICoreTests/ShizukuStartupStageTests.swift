import Foundation
import XCTest
@testable import SIMAICore

final class ShizukuStartupStageTests: XCTestCase {
    func testStartupStageOptionalAndDoesNotMarkAudioReady() throws {
        let old = """
        {"schema":1,"session":"original","running":true,"state":"IDLE","seq":1,"events":[],"shizukuReady":true,"shizukuAudioReady":false}
        """
        let new = """
        {"schema":1,"session":"original","running":true,"state":"IDLE","seq":1,"events":[],"shizukuReady":true,"shizukuAudioReady":false,"shizukuAudioStartupStage":"MANAGER_REQUIRED"}
        """
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(PhoneBridgeSnapshot.self, from: Data(old.utf8))
        let recovery = try decoder.decode(PhoneBridgeSnapshot.self, from: Data(new.utf8))
        XCTAssertNil(legacy.shizukuAudioStartupStage)
        XCTAssertEqual(recovery.shizukuAudioStartupStage, "MANAGER_REQUIRED")
        XCTAssertEqual(recovery.shizukuAudioReady, false)
        XCTAssertEqual(recovery.shizukuReady, true)
    }
}
