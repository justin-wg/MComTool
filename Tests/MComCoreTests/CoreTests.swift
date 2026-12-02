import XCTest
@testable import MComCore

final class CoreTests: XCTestCase {
    func testHexAndStrictTextEncoding() throws {
        XCTAssertEqual(try DataEncoding.hex.encode("0x01, 0x03:00-FF"), Data([1, 3, 0, 255]))
        XCTAssertThrowsError(try DataEncoding.hex.encode("abc"))
        XCTAssertThrowsError(try DataEncoding.hex.encode("GG"))
        XCTAssertThrowsError(try DataEncoding.ascii.encode("你好"))
        XCTAssertEqual(try DataEncoding.utf8.encode("hi\\r\\n", escapes: true), Data("hi\r\n".utf8))
        XCTAssertThrowsError(try DataEncoding.utf8.encode("\\z", escapes: true))
        XCTAssertEqual(DataEncoding.ascii.decode(Data([0, 0xff, 65])), "\\x00\\xFFA")
    }
    func testBase64AndUTF16() throws {
        let data = Data("你好，开发者".utf8)
        XCTAssertEqual(try DataEncoding.base64.encode(data.base64EncodedString()), data)
        XCTAssertThrowsError(try DataEncoding.base64.encode("%%%"))
        let bytes = try DataEncoding.utf16LE.encode("你好")
        XCTAssertEqual(DataEncoding.utf16LE.decode(bytes), "你好")
        XCTAssertEqual(LineEnding.crlf.data(for: .utf16LE), Data([13, 0, 10, 0]))
    }
    func testModbusReferenceCRCAndFrames() throws {
        let request = ModbusRequest(unit: 1, function: .readHolding, address: 0, quantity: 10)
        XCTAssertEqual(try request.frame().hexString, "01 03 00 00 00 0A C5 CD")
        XCTAssertEqual(ModbusCRC.checksum(Data("123456789".utf8)), 0x4b37)
        XCTAssertTrue(ModbusCRC.valid(try request.frame()))
        let multi = ModbusRequest(unit: 1, function: .writeCoils, address: 0, quantity: 10, values: [1, 0, 1, 0, 1, 0, 1, 0, 1, 1])
        XCTAssertEqual(try multi.frame().prefix(9), Data([1, 15, 0, 0, 0, 10, 2, 0x55, 3]))
    }
    func testModbusProtocolLimitsAndBroadcast() throws {
        XCTAssertThrowsError(try ModbusRequest(unit: 0, function: .readHolding, address: 0).frame())
        XCTAssertThrowsError(try ModbusRequest(unit: 248, function: .readHolding, address: 0).frame())
        XCTAssertThrowsError(try ModbusRequest(unit: 1, function: .readHolding, address: 0, quantity: 126).frame())
        XCTAssertThrowsError(try ModbusRequest(unit: 1, function: .readHolding, address: 65535, quantity: 2).frame())
        XCTAssertThrowsError(try ModbusRequest(unit: 1, function: .writeCoil, address: 0, values: [2]).frame())
        XCTAssertNoThrow(try ModbusRequest(unit: 0, function: .writeRegister, address: 0, values: [123]).frame())
        XCTAssertThrowsError(try ModbusRequest(unit: 1, function: .writeRegisters, address: 0, quantity: 2, values: [1]).frame())
    }
    func testModbusResponseAndException() throws {
        let request = ModbusRequest(unit: 1, function: .readHolding, address: 10, quantity: 2)
        let response = ModbusCRC.append(to: Data([1, 3, 4, 0, 10, 0xff, 0xff]))
        XCTAssertEqual(try request.parseResponse(response), [10, 65535])
        XCTAssertThrowsError(try request.parseResponse(ModbusCRC.append(to: Data([1, 0x83, 2]))))
        XCTAssertThrowsError(try request.parseResponse(ModbusCRC.append(to: Data([1, 3, 2, 0, 10]))))
        let coils = ModbusRequest(unit: 1, function: .readCoils, address: 0, quantity: 5)
        XCTAssertEqual(try coils.parseResponse(ModbusCRC.append(to: Data([1, 1, 1, 0b00010101]))), [1, 0, 1, 0, 1])
        let write = ModbusRequest(unit: 1, function: .writeRegister, address: 3, values: [42])
        XCTAssertEqual(try write.parseResponse(write.frame()), [42])
    }
    func testModbusFragmentationNoiseAndCRCRecovery() throws {
        let frame = ModbusCRC.append(to: Data([1, 3, 4, 0, 10, 0, 20])); var decoder = ModbusResponseDecoder()
        XCTAssertEqual(decoder.feed(Data([99, 3, 255]) + frame.prefix(3)), [])
        XCTAssertEqual(decoder.feed(Data(frame.dropFirst(3)) + frame), [frame, frame])
        var corrupt = frame; corrupt[4] ^= 1
        XCTAssertEqual(decoder.feed(corrupt + frame), [frame])
    }
    func testMQTTConnectPacketAndTopics() throws {
        let packet = try MQTTConfiguration(host: "localhost", clientID: "test", username: "u", password: "p", keepAlive: 30).connectPacket()
        XCTAssertEqual(packet.header, 0x10); XCTAssertEqual(packet.body.prefix(10), Data([0, 4, 77, 81, 84, 84, 4, 0xc2, 0, 30]))
        XCTAssertNoThrow(try MQTTClient.validateTopic("a/+/b/#", filter: true))
        XCTAssertThrowsError(try MQTTClient.validateTopic("a/#/b", filter: true))
        XCTAssertThrowsError(try MQTTClient.validateTopic("a/+b", filter: true))
        XCTAssertThrowsError(try MQTTClient.validateTopic("a/+", filter: false))
        XCTAssertThrowsError(try MQTTClient.string("a\0b"))
    }
    func testMQTTDecoderFragmentedAndCoalescedPackets() throws {
        let packet = MQTTPacket(header: 0x30, body: Data(repeating: 65, count: 200)); let ping = MQTTPacket(header: 0xd0, body: Data())
        var decoder = MQTTDecoder(); XCTAssertEqual(try decoder.feed(Data(packet.wire.prefix(2))), [])
        XCTAssertEqual(try decoder.feed(Data(packet.wire.dropFirst(2)) + ping.wire), [packet, ping])
        var invalid = MQTTDecoder(); XCTAssertThrowsError(try invalid.feed(Data([0x30, 0x80, 0x80, 0x80, 0x80])))
        var reserved = MQTTDecoder(); XCTAssertThrowsError(try reserved.feed(Data([0xd1, 0])))
    }
    func testKnownHashesAndHMAC() throws {
        XCTAssertEqual(try CryptoTools.hash(Data("hello".utf8), algorithm: "MD5").hexString.replacingOccurrences(of: " ", with: "").lowercased(), "5d41402abc4b2a76b9719d911017c592")
        XCTAssertEqual(try CryptoTools.hash(Data("abc".utf8), algorithm: "SHA-256").hexString.replacingOccurrences(of: " ", with: "").lowercased(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try CryptoTools.hash(Data("Hi There".utf8), algorithm: "HMAC-SHA256", key: Data(repeating: 0x0b, count: 20)).hexString.replacingOccurrences(of: " ", with: "").lowercased(), "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    }
    func testAESRoundTripAndTamper() throws {
        let key = try CryptoTools.randomBytes(32), plaintext = Data("你好，AES".utf8), aad = Data("metadata".utf8)
        let encrypted = try CryptoTools.aes(plaintext, key: key, decrypt: false, aad: aad)
        XCTAssertEqual(encrypted.count, plaintext.count + 28)
        XCTAssertEqual(try CryptoTools.aes(encrypted, key: key, decrypt: true, aad: aad), plaintext)
        XCTAssertThrowsError(try CryptoTools.aes(encrypted, key: key, decrypt: true, aad: Data()))
        var tampered = encrypted; tampered[13] ^= 1
        XCTAssertThrowsError(try CryptoTools.aes(tampered, key: key, decrypt: true, aad: aad))
        XCTAssertThrowsError(try CryptoTools.aes(plaintext, key: Data([1]), decrypt: false))
    }
    func testRSAEncryptionAndSignatures() throws {
        let pair = try CryptoTools.generateRSA(); let input = Data("native RSA".utf8)
        let encrypted = try CryptoTools.rsa(input, pem: pair.publicPEM, operation: "加密")
        XCTAssertEqual(try CryptoTools.rsa(encrypted, pem: pair.privatePEM, operation: "解密"), input)
        let signature = try CryptoTools.rsa(input, pem: pair.privatePEM, operation: "签名")
        XCTAssertNoThrow(try CryptoTools.rsa(input, pem: pair.publicPEM, operation: "验签", signature: signature))
        XCTAssertThrowsError(try CryptoTools.rsa(Data("wrong".utf8), pem: pair.publicPEM, operation: "验签", signature: signature))
    }
    func testRSAOpenSSLPEMInteroperability() throws {
        let pair = try CryptoTools.generateRSA(); let message = Data("PKCS8 and SPKI interop".utf8)
        func openssl(_ input: String, arguments: [String]) throws -> String {
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl"); process.arguments = arguments
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe(); process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
            try process.run(); stdin.fileHandleForWriting.write(Data(input.utf8)); try stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ToolError.invalid("OpenSSL 转换测试密钥失败") }; return String(decoding: data, as: UTF8.self)
        }
        let pkcs8 = try openssl(pair.privatePEM, arguments: ["pkcs8", "-topk8", "-nocrypt"])
        let spki = try openssl(pair.privatePEM, arguments: ["rsa", "-pubout"])
        XCTAssertTrue(pkcs8.contains("BEGIN PRIVATE KEY")); XCTAssertTrue(spki.contains("BEGIN PUBLIC KEY"))
        let ciphertext = try CryptoTools.rsa(message, pem: spki, operation: "加密")
        XCTAssertEqual(try CryptoTools.rsa(ciphertext, pem: pkcs8, operation: "解密"), message)
    }
    func testSubnetBoundaryCases() throws {
        let subnet = try NetworkTools.subnet("192.168.1.10/24")
        XCTAssertEqual(NetworkTools.ipString(subnet.network), "192.168.1.0"); XCTAssertEqual(subnet.hostCount, 254)
        XCTAssertEqual(NetworkTools.ipString(subnet.broadcast), "192.168.1.255")
        XCTAssertEqual(try NetworkTools.subnet("0.0.0.0/0").hostCount, 4_294_967_294)
        XCTAssertEqual(try NetworkTools.subnet("192.168.1.1/31").hostCount, 2)
        XCTAssertEqual(try NetworkTools.subnet("255.255.255.255/32").hostCount, 1)
        XCTAssertThrowsError(try NetworkTools.subnet("1.2.3.4/33")); XCTAssertThrowsError(try NetworkTools.parseIP("256.1.1.1"))
        XCTAssertEqual(NetworkTools.ipString(try NetworkTools.parseIP("10.2.3.4")), "10.2.3.4")
    }
    func testJSONAndTOMLRoundTrip() throws {
        let json = "{\"name\":\"设备\",\"enabled\":true,\"ports\":[80,443],\"server\":{\"host\":\"localhost\",\"rate\":1.5}}"
        let toml = try FormatTools.convert(json, from: .json, to: .toml)
        let converted = try FormatTools.convert(toml, from: .toml, to: .json)
        XCTAssertEqual(try FormatTools.convert(json, from: .json, to: .json), converted)
        XCTAssertThrowsError(try FormatTools.convert("{\"v\":null}", from: .json, to: .toml))
    }
    func testTOMLQuotedKeysArraysAndErrors() throws {
        let parsed = try SimpleTOML.parse("title = 'a # b' # comment\n\"a.b\" = 0xFF\nvalues = [\n1, 2,\n3,\n]\n[server]\noptions = { enabled = true, retries = 3 }")
        XCTAssertEqual(parsed["title"] as? String, "a # b"); XCTAssertEqual(parsed["a.b"] as? Int64, 255)
        XCTAssertEqual((parsed["values"] as? [Any])?.count, 3)
        XCTAssertThrowsError(try SimpleTOML.parse("a=1\na=2"))
        XCTAssertThrowsError(try SimpleTOML.parse("[[users]]\nname='A'"))
        XCTAssertThrowsError(try SimpleTOML.parse("a=1\n[a]\nb=2"))
        XCTAssertThrowsError(try SimpleTOML.parse("a=01"))
    }
    func testXMLAttributesRepeatedElementsAndExternalEntityRejection() throws {
        let xml = "<device id=\"1\"><value>10</value><value>20</value><name>A &amp; B</name></device>"
        let json = try FormatTools.convert(xml, from: .xml, to: .json)
        XCTAssertTrue(json.contains("@attributes")); XCTAssertTrue(json.contains("A & B"))
        let output = try FormatTools.convert(json, from: .json, to: .xml)
        XCTAssertEqual(try FormatTools.convert(output, from: .xml, to: .json), json)
        XCTAssertThrowsError(try FormatTools.convert("<!DOCTYPE a [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><a>&x;</a>", from: .xml, to: .json))
        XCTAssertThrowsError(try FormatTools.convert("<p>Hello <b>bold</b> world</p>", from: .xml, to: .json))
    }
    func testTimeZonesAndTimestampUnits() throws {
        let seconds = try TimeTools.convert("0", zoneID: "UTC")
        XCTAssertTrue(seconds.contains("1970-01-01T00:00:00.000Z"))
        XCTAssertEqual(try TimeTools.convert("1000", zoneID: "UTC", unit: "毫秒"), try TimeTools.convert("1", zoneID: "UTC", unit: "秒"))
        XCTAssertTrue(try TimeTools.convert("1970-01-01 08:00:00", zoneID: "Asia/Shanghai").contains("Unix 秒        0.000"))
        XCTAssertThrowsError(try TimeTools.convert("invalid")); XCTAssertThrowsError(try TimeTools.convert("0", zoneID: "invalid"))
    }
    func testDiffRegexAndTextStatistics() throws {
        let diff = try TextTools.diff("a\nb\nc", "a\nnew\nc")
        XCTAssertTrue(diff.contains("- b")); XCTAssertTrue(diff.contains("+ new"))
        XCTAssertEqual(try TextTools.regex("id=42", pattern: "id=(\\d+)", replacement: "value:$1", insensitive: false), "value:42")
        XCTAssertThrowsError(try TextTools.regex("a", pattern: "[", replacement: nil, insensitive: false))
        XCTAssertEqual(TextTools.lines("a\nb\na", operation: "去重"), "a\nb")
        XCTAssertTrue(TextTools.statistics("你好").contains("UTF-8 字节     6"))
    }
    func testColorConversionAndContrast() throws {
        XCTAssertEqual(try RGBA.parse("#abc").hex, "#AABBCC")
        XCTAssertEqual(try RGBA.parse("#abcd").hex, "#AABBCCDD")
        XCTAssertThrowsError(try RGBA.parse("#GGGGGG"))
        XCTAssertEqual(RGBA(r: 0, g: 0, b: 0).contrast(with: RGBA(r: 1, g: 1, b: 1)), 21, accuracy: 0.001)
        let color = try RGBA.parse("#2563EB"); let hsl = color.hsl
        XCTAssertEqual(RGBA.hsl(hsl.0, hsl.1, hsl.2).hex, color.hex)
    }
    func testWebAndHardwareUtilities() throws {
        XCTAssertEqual(WebTools.unescapeHTML(WebTools.escapeHTML("<x>&\"'")), "<x>&\"'")
        XCTAssertEqual(WebTools.unescapeHTML("&#x4f60;&#22909;"), "你好")
        XCTAssertEqual(try WebTools.jsonPointer("{\"a/b\":{\"~\":[10]}}", pointer: "/a~1b/~0/0"), "10")
        XCTAssertTrue(WebTools.status("404").contains("Not Found"))
        XCTAssertTrue(HardwareTools.checksum(Data("123456789".utf8)).contains("CBF43926"))
        XCTAssertTrue(try HardwareTools.number("0xff", radix: 16).contains("DEC    255"))
        XCTAssertThrowsError(try HardwareTools.number("-1", radix: 10))
    }
}
