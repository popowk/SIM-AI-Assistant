import Foundation
import XCTest
@testable import SIMAICore

final class UpdateChannelTests: XCTestCase {
    func testStableDefaultAndExplicitTestingPreference() {
        XCTAssertEqual(UpdateChannel.selected(nil), .stable)
        XCTAssertEqual(UpdateChannel.selected("invalid"), .stable)
        XCTAssertEqual(UpdateChannel.selected("stable"), .stable)
        XCTAssertEqual(UpdateChannel.selected("testing"), .testing)
    }
    func testEveryEndpointStaysWithinSelectedChannel() {
        for channel in UpdateChannel.allCases {
            XCTAssertEqual(channel.catalogURL.host, "api.github.com")
            XCTAssertTrue(channel.catalogURL.path.hasSuffix("/" + channel.tag))
            for source in DownloadSource.allCases {
                XCTAssertTrue(source.releasePage(channel: channel).path.hasSuffix("/" + channel.tag))
                let bases = source.assetBases(channel: channel)
                XCTAssertTrue(bases.allSatisfy { $0.path.hasSuffix("/" + channel.tag) || $0.path.hasSuffix("/" + channel.tag + "/") })
                XCTAssertEqual(bases.last?.host, "github.com")
            }
        }
        XCTAssertEqual(DownloadSource.official.releasePage().lastPathComponent, "stable-latest")
        XCTAssertEqual(DownloadSource.domestic.releasePage(channel: .testing).lastPathComponent, "dev-latest")
    }
}
