import XCTest
@testable import SIMAICore

final class LocalCaptureConsentTests: XCTestCase {
    func testAutomaticCaptureRequiresEveryGate() {
        for mask in 0..<16 {
            XCTAssertEqual(LocalCaptureConsent.canStartAutomatically(
                configured: mask & 1 != 0, ownedCall: mask & 2 != 0,
                connected: mask & 4 != 0, destinationReady: mask & 8 != 0),
                mask == 15)
        }
    }
    func testRevocationRemainsAvailableWithoutSpokenConsentPrompts() {
        XCTAssertTrue(LocalCaptureConsent.revokes("请停止录音"))
        XCTAssertTrue(LocalCaptureConsent.revokes("不要发送文字"))
        XCTAssertTrue(LocalCaptureConsent.revokes("我不同意"))
        XCTAssertFalse(LocalCaptureConsent.revokes("你好"))
    }
}
