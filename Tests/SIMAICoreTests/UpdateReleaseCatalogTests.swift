import Foundation
import XCTest
@testable import SIMAICore

final class UpdateReleaseCatalogTests: XCTestCase {
    func testNewestValidUploadedManifest() throws {
        let data = Data(#"{"assets":[{"name":"SIMAI-update-build-96.json","state":"uploaded","size":100},{"name":"SIMAI-update-build-97.json","state":"uploaded","size":100},{"name":"SIMAI-update-build-99.json","state":"starter","size":100},{"name":"SIMAI-update-build-099.json","state":"uploaded","size":100},{"name":"SIMAI-update-build-100.json","state":"uploaded","size":999999},{"name":"SIMAI-update-manifest.json","state":"uploaded","size":100}]}"#.utf8)
        let catalog = try JSONDecoder().decode(UpdateReleaseCatalog.self, from: data)
        XCTAssertEqual(catalog.latestManifest?.build, 97)
        XCTAssertEqual(catalog.latestManifest?.name, "SIMAI-update-build-97.json")
    }
    func testLegacyCatalogFallsBackToRollingManifest() throws {
        let data = Data(#"{"assets":[{"name":"SIMAI-update-manifest.json","state":"uploaded","size":100}]}"#.utf8)
        let catalog = try JSONDecoder().decode(UpdateReleaseCatalog.self, from: data)
        XCTAssertNil(catalog.latestManifest)
    }
}
