import XCTest
@testable import SIMAICore

final class CallAudioReconnectPolicyTests: XCTestCase {
    func testOnlyOwnedLocalV2WirelessCallMayRetry() {
        func allowed(owned: Bool = true, wifi: Bool = true, v2: Bool = true,
                     reason: String = "AUDIO_REMOTE_CLOSED", stopped: Bool = false,
                     attempts: Int = 0, elapsed: TimeInterval = 30) -> Bool {
            CallAudioReconnectPolicy.mayRetry(ownedLocalCall: owned, wireless: wifi,
                sequenced: v2, reason: reason, stopped: stopped, attempts: attempts, elapsed: elapsed)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(owned: false))
        XCTAssertFalse(allowed(wifi: false))
        XCTAssertFalse(allowed(v2: false))
        XCTAssertFalse(allowed(reason: "AUDIO_SEQUENCE_INVALID"))
        XCTAssertFalse(allowed(stopped: true))
        XCTAssertFalse(allowed(attempts: 2))
        XCTAssertFalse(allowed(elapsed: 581))
    }
}
