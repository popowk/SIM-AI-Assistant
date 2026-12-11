import Foundation
import XCTest
@testable import SIMAICore

final class RecordingMaintenancePolicyTests: XCTestCase {
    func testRetentionRequiresOptInAndArchiveIdentity() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-8 * 86_400)
        let id = UUID().uuidString
        XCTAssertFalse(RecordingMaintenancePolicy.eligible(id: id, lastModified: old, now: now, days: 0))
        XCTAssertFalse(RecordingMaintenancePolicy.eligible(id: id, lastModified: old, now: now, days: 1))
        XCTAssertFalse(RecordingMaintenancePolicy.eligible(id: "未完成-" + id, lastModified: old, now: now, days: 7))
        XCTAssertFalse(RecordingMaintenancePolicy.eligible(id: id, lastModified: now, now: now, days: 7))
        XCTAssertTrue(RecordingMaintenancePolicy.eligible(id: id, lastModified: old, now: now, days: 7))
    }
    func testRetentionNeverResurrectsMatchingCheckpoint() {
        let now = Date()
        let old = now.addingTimeInterval(-30 * 86_400)
        let id = UUID().uuidString
        XCTAssertTrue(RecordingMaintenancePolicy.eligible(id: id, lastModified: old, now: now, days: 7))
        XCTAssertFalse(RecordingMaintenancePolicy.eligible(id: id, lastModified: old, now: now, days: 7, hasCheckpoint: true))
    }
    func testGapTrackerDoesNotCountNormalPacing() {
        var tracker = PCMGapTracker()
        XCTAssertFalse(tracker.observe(1))
        XCTAssertFalse(tracker.observe(1.02))
        XCTAssertTrue(tracker.observe(1.52))
        XCTAssertFalse(tracker.observe(1.54))
        XCTAssertEqual(tracker.count, 1)
        XCTAssertEqual(tracker.maxGapMs, 500)
    }
}
