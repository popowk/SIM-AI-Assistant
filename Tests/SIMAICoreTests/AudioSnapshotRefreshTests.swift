import XCTest
@testable import SIMAICore

final class AudioSnapshotRefreshTests: XCTestCase {
    func testPreservesProbeForUnchangedAuthorizedInput() {
        let input = AudioDeviceSnapshot(id: "1", displayName: "Input", sampleRate: 48000,
            isDefaultInput: true, isDefaultOutput: false)
        let previous = AudioSnapshot(devices: [input], microphonePermission: "已授权", lastProbePeak: 0.25)
        let observed = AudioSnapshot(devices: [input], microphonePermission: "已授权")
        XCTAssertEqual(observed.preservingProbe(from: previous), previous)
    }

    func testDoesNotCarryProbeAcrossInputOrPermissionChanges() {
        let input = AudioDeviceSnapshot(id: "1", displayName: "Input", isDefaultInput: true, isDefaultOutput: false)
        let other = AudioDeviceSnapshot(id: "2", displayName: "Other", isDefaultInput: true, isDefaultOutput: false)
        let previous = AudioSnapshot(devices: [input], microphonePermission: "已授权", lastProbePeak: 0.25)
        XCTAssertNil(AudioSnapshot(devices: [other], microphonePermission: "已授权").preservingProbe(from: previous).lastProbePeak)
        XCTAssertNil(AudioSnapshot(devices: [input], microphonePermission: "已拒绝").preservingProbe(from: previous).lastProbePeak)
        XCTAssertNil(AudioSnapshot(microphonePermission: "已授权").preservingProbe(from: previous).lastProbePeak)
    }
}
