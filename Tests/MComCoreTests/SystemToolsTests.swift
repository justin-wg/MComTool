import XCTest
@testable import MComCore

final class SystemToolsTests: XCTestCase {
    func testBinaryPlistAndJSONPreserveSpecialTypesAndNumbers() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123456)
        let input: [String: Any] = ["date": date, "data": Data([0, 255, 1]), "boolean": true, "integer": Int64.max, "array": ["你好", 42]]
        let binary = try PropertyListTools.serialize(input, format: .binary)
        let parsed = try PropertyListTools.parse(binary)
        XCTAssertEqual(parsed.format, .binary)
        let json = try PropertyListTools.json(parsed.object)
        XCTAssertTrue(json.contains("base64")); XCTAssertTrue(json.contains("iso8601"))
        let restored = try XCTUnwrap(try PropertyListTools.parseJSON(json) as? [String: Any])
        XCTAssertEqual(restored["data"] as? Data, Data([0, 255, 1]))
        XCTAssertEqual(try XCTUnwrap(restored["date"] as? Date).timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 0.000001)
        XCTAssertEqual((restored["integer"] as? NSNumber)?.int64Value, Int64.max)
        XCTAssertEqual(restored["boolean"] as? Bool, true)
        XCTAssertNoThrow(try PropertyListTools.parse(Data(try PropertyListTools.xml(restored).utf8)))
    }

    func testPlistTagCollisionAndInvalidInputs() throws {
        let original: [String: Any] = ["$plist": "data", "base64": "this is literal text", "nested": ["$plist": "date", "iso8601": "literal"]]
        let decoded = try XCTUnwrap(try PropertyListTools.parseJSON(PropertyListTools.json(original)) as? [String: Any])
        XCTAssertEqual(decoded["base64"] as? String, "this is literal text")
        XCTAssertEqual((decoded["nested"] as? [String: String])?["iso8601"], "literal")
        XCTAssertThrowsError(try PropertyListTools.parse(Data("not a plist".utf8)))
        XCTAssertThrowsError(try PropertyListTools.parseJSON("{\"key\":null}"))
        XCTAssertThrowsError(try PropertyListTools.parseJSON("{\"$plist\":\"data\",\"base64\":\"!bad\"}"))
        XCTAssertThrowsError(try PropertyListTools.parseJSON("{\"$plist\":\"date\",\"iso8601\":\"bad date\"}"))
        XCTAssertThrowsError(try PropertyListTools.json(["number": Double.infinity]))
    }

    func testLsofNulFieldsIPv6StatesAndProcessContext() {
        let fixture = "p123\0cMy App\0u501\0Ldeveloper\0\nf7\0tIPv6\0PTCP\0n[::1]:8080\0TST=LISTEN\0\nf8\0tIPv4\0PTCP\0n127.0.0.1:51000->10.0.0.2:443\0TST=ESTABLISHED\0\np234\0cdns\0u0\0Lroot\0\nf4\0tIPv6\0PUDP\0n*:5353\0\n"
        let rows = SystemInspectionTools.parseLSOF(fixture)
        XCTAssertEqual(rows.count, 3)
        let listening = rows.first { $0.state == "LISTEN" }
        XCTAssertEqual(listening?.pid, 123); XCTAssertEqual(listening?.command, "My App")
        XCTAssertEqual(listening?.localAddress, "[::1]:8080"); XCTAssertEqual(listening?.localPort, "8080")
        let connected = rows.first { $0.state == "ESTABLISHED" }
        XCTAssertEqual(connected?.remoteAddress, "10.0.0.2:443"); XCTAssertEqual(connected?.remotePort, "443")
        let udp = rows.first { $0.protocolName == "UDP" }
        XCTAssertEqual(udp?.user, "root"); XCTAssertEqual(udp?.state, ""); XCTAssertEqual(udp?.localPort, "5353")
    }

    func testLsofSkipsNonSocketsAndDoesNotLeakFileState() {
        let fixture = "p10\ncfirst\nf1\ntREG\nn/tmp/file\nf2\ntIPv4\nPTCP\nn*:9000\nTST=LISTEN\nf3\ntIPv4\nPUDP\nn*:9001\np20\ncsecond\nf1\ntIPv4\nPTCP\nn*:80\nTST=LISTEN\n"
        let rows = SystemInspectionTools.parseLSOF(fixture)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.pid, 20)
        XCTAssertEqual(rows.first { $0.localPort == "9001" }?.state, "")
        XCTAssertTrue(SystemInspectionTools.networkTSV(rows).contains("second"))
        XCTAssertEqual(SystemInspectionTools.parseLSOF("warning: no fields"), [])
    }

    func testMachOThinUniversalAndTruncation() throws {
        let arm = Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0, 0, 1])
        XCTAssertEqual(try SystemInspectionTools.machOArchitectures(arm), ["arm64"])
        var fat = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 2])
        fat.append(contentsOf: [1, 0, 0, 7]); fat.append(Data(repeating: 0, count: 16))
        fat.append(contentsOf: [1, 0, 0, 12]); fat.append(Data(repeating: 0, count: 16))
        XCTAssertEqual(try SystemInspectionTools.machOArchitectures(fat), ["x86_64", "arm64"])
        XCTAssertThrowsError(try SystemInspectionTools.machOArchitectures(Data(fat.prefix(10))))
        XCTAssertThrowsError(try SystemInspectionTools.machOArchitectures(Data("#!/bin/sh".utf8)))
    }
}
