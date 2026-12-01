import Foundation
import XCTest
@testable import SIMAICore

final class EmergencyPCMChunkTests: XCTestCase {
    func testStrictCheckpointHeader() {
        var header = Data([82,73,70,70,164,2,0,0,87,65,86,69,102,109,116,32,16,0,0,0,1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,128,2,0,0])
        header.append(Data(repeating: 7, count: 640))
        XCTAssertEqual(EmergencyPCMChunk.decode(header), Data(repeating: 7, count: 640))
        var invalid = header
        invalid[24] = 0
        XCTAssertNil(EmergencyPCMChunk.decode(invalid))
        XCTAssertNil(EmergencyPCMChunk.decode(Data(header.dropLast())))
    }
}
