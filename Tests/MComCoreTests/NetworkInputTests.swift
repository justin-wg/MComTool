import XCTest
@testable import MComCore

final class NetworkInputTests: XCTestCase {
    func testMasksConvertToEveryPrefixAndPreserveSubnetResults() throws {
        for prefix in 0...32 {
            let expected = try NetworkTools.subnet("192.168.10.37/\(prefix)")
            let mask = NetworkTools.ipString(expected.mask)
            XCTAssertEqual(try NetworkTools.prefix(forMask: mask), prefix)
            XCTAssertEqual(try NetworkTools.subnet(address: "192.168.10.37", mask: mask), expected)
        }
        for invalid in ["255.0.255.0", "127.255.255.0", "255.255.255.1", "255.256.0.0", "255.255.255"] {
            XCTAssertThrowsError(try NetworkTools.prefix(forMask: invalid))
        }
        XCTAssertThrowsError(try NetworkTools.subnet(address: "192.168.1.10/garbage", mask: "255.255.255.0"))
        XCTAssertThrowsError(try NetworkTools.subnet(address: "192.168.1.10/24/99", mask: "255.255.255.0"))
    }
    func testStatusDefaultShowsCommonAndSearchIncludesLessCommonCodes() {
        let common = WebTools.status("")
        XCTAssertTrue(common.contains("200  OK"))
        XCTAssertTrue(common.contains("404  Not Found"))
        XCTAssertFalse(common.contains("207  Multi-Status"))
        XCTAssertTrue(WebTools.status("207").contains("Multi-Status"))
        XCTAssertTrue(WebTools.status("", includeAll: true).contains("207  Multi-Status"))
        XCTAssertTrue(WebTools.status("频率").contains("429"))
    }
}
