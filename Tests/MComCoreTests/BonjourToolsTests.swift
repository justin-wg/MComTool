import XCTest
@testable import MComCore
final class BonjourToolsTests: XCTestCase {
    func testTypes() throws {
        XCTAssertEqual(try BonjourTools.validateType(" _mqtt._tcp. "), "_mqtt._tcp")
        XCTAssertEqual(try BonjourTools.validateType("_device._udp"), "_device._udp")
        XCTAssertEqual(try BonjourTools.validateType("_HTTP._TCP."), "_http._tcp")
        for type in ["http", "http._tcp", "_http.tcp", "_http._udp.local.", "_bad type._tcp", "_a._icmp", "_abcdefghijklmnop._tcp"] { XCTAssertThrowsError(try BonjourTools.validateType(type)) }
    }
    func testTXTBinaryFlagsEmptyAndTruncated() {
        var data = Data()
        for entry in [Data("path=/api".utf8), Data("flag".utf8), Data("empty=".utf8), Data([98, 105, 110, 61, 0xff])] { data.append(UInt8(entry.count)); data.append(entry) }
        data.append(contentsOf: [8, 97, 98])
        let values = BonjourTools.decodeTXT(data)
        XCTAssertEqual(values["path"], "/api"); XCTAssertEqual(values["flag"], ""); XCTAssertEqual(values["empty"], ""); XCTAssertEqual(values["bin"], "HEX: FF")
        XCTAssertEqual(values.count, 4)
    }
}
