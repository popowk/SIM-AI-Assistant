import XCTest
@testable import SIMAICore

final class CallMicrophonePermissionRequestTests: XCTestCase {
    func testRequiresKnownAudioAndPhoneIdentity() {
        XCTAssertNil(CallMicrophonePermissionRequest(audioSession: "", phoneSession: "phone", sequence: 1))
        XCTAssertNil(CallMicrophonePermissionRequest(audioSession: "pcm", phoneSession: "", sequence: 1))
        XCTAssertNil(CallMicrophonePermissionRequest(audioSession: "pcm", phoneSession: "phone", sequence: 0))
    }

    func testPermissionCannotTransferToNewCallOrStream() throws {
        let request = try XCTUnwrap(CallMicrophonePermissionRequest(audioSession: "pcm", phoneSession: "phone", sequence: 7))
        XCTAssertTrue(request.matches(audioSession: "pcm", phoneSession: "phone", sequence: 7))
        XCTAssertFalse(request.matches(audioSession: "new-pcm", phoneSession: "phone", sequence: 7))
        XCTAssertFalse(request.matches(audioSession: "pcm", phoneSession: "phone", sequence: 9))
        XCTAssertFalse(request.matches(audioSession: "pcm", phoneSession: "new-phone", sequence: 7))
    }

    func testNewRequestSupersedesOldEvenDuringSameCall() throws {
        let first = try XCTUnwrap(CallMicrophonePermissionRequest(audioSession: "pcm", phoneSession: "phone", sequence: 7))
        let second = try XCTUnwrap(CallMicrophonePermissionRequest(audioSession: "pcm", phoneSession: "phone", sequence: 7))
        XCTAssertNotEqual(first, second)
    }
}
