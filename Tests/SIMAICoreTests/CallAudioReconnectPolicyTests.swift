import XCTest
@testable import SIMAICore

final class CallAudioReconnectPolicyTests: XCTestCase {
    func testLocalTakeoverRequiresOwnedCallAndReadyEngine() {
        XCTAssertTrue(CallAudioReconnectPolicy.mayResumeLocal(ownedCall: true, localEngineReady: true))
        XCTAssertFalse(CallAudioReconnectPolicy.mayResumeLocal(ownedCall: false, localEngineReady: true))
        XCTAssertFalse(CallAudioReconnectPolicy.mayResumeLocal(ownedCall: true, localEngineReady: false))
        XCTAssertFalse(CallAudioReconnectPolicy.mayResumeLocal(ownedCall: false, localEngineReady: false))
    }
    func testGPTRecoveryRequiresPreviouslyEnabledRoute() {
        func allowed(configured: Bool = true, local: Bool = false,
                     forwarding: Bool = true, recovering: Bool = false) -> Bool {
            CallAudioReconnectPolicy.mayResumeGPT(configured: configured, localEngineActive: local,
                forwarding: forwarding, recovering: recovering)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(configured: false))
        XCTAssertFalse(allowed(local: true))
        XCTAssertFalse(allowed(forwarding: false))
        XCTAssertFalse(allowed(recovering: true))
    }
    func testOnlyOwnedIdentityGuardedCallMayRetry() {
        func allowed(owned: Bool = true, guarded: Bool = true, v2: Bool = true,
                     reason: String = "AUDIO_REMOTE_CLOSED", stopped: Bool = false,
                     attempts: Int = 0, elapsed: TimeInterval = 30) -> Bool {
            CallAudioReconnectPolicy.mayRetry(ownedCall: owned, identityGuarded: guarded,
                sequenced: v2, reason: reason, stopped: stopped, attempts: attempts, elapsed: elapsed)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(owned: false))
        XCTAssertFalse(allowed(guarded: false))
        XCTAssertFalse(allowed(v2: false))
        XCTAssertFalse(allowed(reason: "AUDIO_SEQUENCE_INVALID"))
        XCTAssertFalse(allowed(stopped: true))
        XCTAssertFalse(allowed(attempts: 2))
        XCTAssertFalse(allowed(elapsed: 581))
    }
}
