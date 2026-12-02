import XCTest
@testable import MComCore

final class SpeedTestToolsTests: XCTestCase {
    func testNodeRequestsPreserveQueryAndBoundGeneratedPayload() throws {
        let node = try SpeedTestNode(name: "本机", downloadURL: XCTUnwrap(URL(string: "https://example.test/down?token=abc&bytes=99&bytes=88")))
        let url = try node.downloadRequestURL(bytes: 4 * 1_024 * 1_024)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.filter { $0.name == "bytes" }.map(\.value), ["4194304"])
        XCTAssertTrue(items.contains { $0.name == "token" && $0.value == "abc" })
        XCTAssertTrue(items.contains { $0.name == "mcomNonce" })
        XCTAssertThrowsError(try node.downloadRequestURL(bytes: 0))
        XCTAssertThrowsError(try node.downloadRequestURL(bytes: 65 * 1_024 * 1_024))
        let libre = try XCTUnwrap(SpeedTestTools.publicNodes.first { $0.kind == .libreSpeed })
        XCTAssertTrue(try libre.downloadRequestURL(bytes: 4 * 1_024 * 1_024).absoluteString.contains("ckSize=4"))
        XCTAssertThrowsError(try libre.downloadRequestURL(bytes: 1_024))
    }

    func testDomesticSelectionDoesNotAssumeForeignNodesAreLocal() throws {
        XCTAssertTrue(SpeedTestTools.candidates(region: .domestic, customNodes: []).isEmpty)
        let down = try XCTUnwrap(URL(string: "https://example.test/down"))
        let local = try SpeedTestNode(name: "国内自建", domestic: true, downloadURL: down)
        let foreign = try SpeedTestNode(name: "国外自建", downloadURL: down)
        XCTAssertEqual(SpeedTestTools.candidates(region: .domestic, customNodes: [foreign, local]).map(\.id), [local.id])
        XCTAssertEqual(SpeedTestTools.candidates(region: .custom, customNodes: [foreign, local]).count, 2)
        XCTAssertThrowsError(try SpeedTestNode(name: "错误", downloadURL: XCTUnwrap(URL(string: "https://user:secret@example.test/down"))))
        XCTAssertThrowsError(try SpeedTestNode(name: "错误", kind: .libreSpeed, downloadURL: down))
    }

    func testTransferUnitsAndLatencyStatisticsDoNotInventInvalidResults() {
        XCTAssertEqual(SpeedTestTools.megabitsPerSecond(bytes: 12_500_000, seconds: 1), 100)
        XCTAssertNil(SpeedTestTools.megabitsPerSecond(bytes: 0, seconds: 1))
        XCTAssertNil(SpeedTestTools.megabitsPerSecond(bytes: 1, seconds: 0))
        XCTAssertNil(SpeedTestTools.megabitsPerSecond(bytes: 1, seconds: .infinity))
        XCTAssertEqual(SpeedTestTools.median([30, 10, 20, 40]), 25)
        XCTAssertEqual(SpeedTestTools.median([.nan, 10, 30, 20]), 20)
        XCTAssertEqual(SpeedTestTools.jitter([10, 25, 15]), 12.5)
        XCTAssertNil(SpeedTestTools.jitter([10]))
    }
}
