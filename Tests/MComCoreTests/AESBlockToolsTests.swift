import XCTest
@testable import MComCore

/// Known-answer vectors are from NIST SP 800-38A Appendix F (ECB/CBC/CFB128/OFB/CTR).
/// https://nvlpubs.nist.gov/nistpubs/legacy/sp/nistspecialpublication800-38a.pdf
final class AESBlockToolsTests: XCTestCase {
    private func hex(_ text: String) throws -> Data { try DataEncoding.hex.encode(text) }
    private let plain = "6bc1bee22e409f96e93d7e117393172a ae2d8a571e03ac9c9eb76fac45af8e51 30c81c46a35ce411e5fbc1191a0a52ef f69f2445df4f9b17ad2b417be66c3710"
    private let iv = "000102030405060708090a0b0c0d0e0f"
    private let counter = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
    private let keys = ["2b7e151628aed2a6abf7158809cf4f3c", "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b", "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4"]

    private func assertVector(mode: AESBlockMode, key: String, iv: String = "", ciphertext: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let input = try hex(plain), expected = try hex(ciphertext), key = try hex(key), iv = try hex(iv)
        XCTAssertEqual(try AESBlockTools.crypt(input, key: key, iv: iv, mode: mode, padding: .none), expected, file: file, line: line)
        XCTAssertEqual(try AESBlockTools.crypt(expected, key: key, iv: iv, mode: mode, padding: .none, decrypt: true), input, file: file, line: line)
    }

    func testNISTECB128192256KnownAnswers() throws {
        let outputs = [
            "3ad77bb40d7a3660a89ecaf32466ef97 f5d3d58503b9699de785895a96fdbaaf 43b1cd7f598ece23881b00e3ed030688 7b0c785e27e8ad3f8223207104725dd4",
            "bd334f1d6e45f25ff712a214571fa5cc 974104846d0ad3ad7734ecb3ecee4eef ef7afd2270e2e60adce0ba2face6444e 9a4b41ba738d6c72fb16691603c18e0e",
            "f3eed1bdb5d2a03c064b5a7e3db181f8 591ccb10d410ed26dc5ba74a31362870 b6ed21b99ca6f4f9f153e7b1beafed1d 23304b7a39f9f3ff067d8d8f9e24ecc7"
        ]
        for index in keys.indices { try assertVector(mode: .ecb, key: keys[index], ciphertext: outputs[index]) }
    }

    func testNISTCBC128192256KnownAnswers() throws {
        let outputs = [
            "7649abac8119b246cee98e9b12e9197d 5086cb9b507219ee95db113a917678b2 73bed6b8e3c1743b7116e69e22229516 3ff1caa1681fac09120eca307586e1a7",
            "4f021db243bc633d7178183a9fa071e8 b4d9ada9ad7dedf4e5e738763f69145a 571b242012fb7ae07fa9baac3df102e0 08b0e27988598881d920a9e64f5615cd",
            "f58c4c04d6e5f1ba779eabfb5f7bfbd6 9cfc4e967edb808d679f777bc6702c7d 39f23369a9d9bacfa530e26304231461 b2eb05e2c39be9fcda6c19078c6a9d1b"
        ]
        for index in keys.indices { try assertVector(mode: .cbc, key: keys[index], iv: iv, ciphertext: outputs[index]) }
    }

    func testNISTCTR128192256KnownAnswers() throws {
        let outputs = [
            "874d6191b620e3261bef6864990db6ce 9806f66b7970fdff8617187bb9fffdff 5ae4df3edbd5d35e5b4f09020db03eab 1e031dda2fbe03d1792170a0f3009cee",
            "1abc932417521ca24f2b0459fe7e6e0b 090339ec0aa6faefd5ccc2c6f4ce8e94 1e36b26bd1ebc670d1bd1d665620abf7 4f78a7f6d29809585a97daec58c6b050",
            "601ec313775789a5b7a7f504bbf3d228 f443e3ca4d62b59aca84e990cacaf5c5 2b0930daa23de94ce87017ba2d84988d dfc9c58db67aada613c2dd08457941a6"
        ]
        for index in keys.indices { try assertVector(mode: .ctr, key: keys[index], iv: counter, ciphertext: outputs[index]) }
    }

    func testNISTCFB128AndOFBKnownAnswersIncludingPartialLastBlock() throws {
        let vectors: [(AESBlockMode, String)] = [
            (.cfb, "3b3fd92eb72dad20333449f8e83cfb4a c8a64537a0b3a93fcde3cdad9f1ce58b 26751f67a3cbb140b1808cf187a4f4df c04b05357c5d1c0eeac4c66f9ff7f2e6"),
            (.ofb, "3b3fd92eb72dad20333449f8e83cfb4a 7789508d16918f03f53c52dac54ed825 9740051e9c5fecf64344f7a82260edcc 304c6528f659c77866a510d9c1d6ae5e")
        ]
        for (mode, ciphertext) in vectors {
            try assertVector(mode: mode, key: keys[0], iv: iv, ciphertext: ciphertext)
            let input = Data(try hex(plain).prefix(23)), expected = Data(try hex(ciphertext).prefix(23))
            XCTAssertEqual(try AESBlockTools.crypt(input, key: hex(keys[0]), iv: hex(iv), mode: mode, padding: .none), expected)
            XCTAssertEqual(try AESBlockTools.crypt(expected, key: hex(keys[0]), iv: hex(iv), mode: mode, padding: .none, decrypt: true), input)
        }
    }

    func testPKCS7AndPKCS5AliasAndFullBlockPadding() throws {
        let key = try hex(keys[0]), iv = try hex(iv)
        for length in [0, 1, 15, 16, 17, 31, 32, 33] {
            let input = Data((0..<length).map { UInt8($0) })
            for mode in [AESBlockMode.cbc, .ecb] {
                let selectedIV = mode == .ecb ? Data() : iv
                let encrypted = try AESBlockTools.crypt(input, key: key, iv: selectedIV, mode: mode, padding: .pkcs7)
                XCTAssertEqual(encrypted.count, (length / 16 + 1) * 16)
                XCTAssertEqual(encrypted, try AESBlockTools.crypt(input, key: key, iv: selectedIV, mode: mode, padding: .pkcs5))
                XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: key, iv: selectedIV, mode: mode, padding: .pkcs7, decrypt: true), input)
                XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: key, iv: selectedIV, mode: mode, padding: .pkcs5, decrypt: true), input)
            }
        }
        // Decrypt the padded ciphertext with NoPadding to inspect the independently specified PKCS7 rule.
        let input = Data(repeating: 0xAA, count: 16)
        let encrypted = try AESBlockTools.crypt(input, key: key, iv: iv, padding: .pkcs7)
        let padded = try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .none, decrypt: true)
        XCTAssertEqual(padded, input + Data(repeating: 16, count: 16))
    }

    func testZeroPaddingDoesNotLoseLegitimateTrailingZeros() throws {
        let input = Data([0x41, 0x42, 0, 0]), key = try hex(keys[0]), iv = try hex(iv)
        let encrypted = try AESBlockTools.crypt(input, key: key, iv: iv, padding: .zero)
        XCTAssertEqual(encrypted.count, 16)
        XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true), input + Data(repeating: 0, count: 12))
        XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true, originalLength: 4), input)
        XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true, originalLength: 1))
        XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true, originalLength: 0))
        XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true, originalLength: 17))
        XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .zero, decrypt: true, originalLength: -1))
        XCTAssertEqual(try AESBlockTools.crypt(Data(repeating: 0, count: 16), key: key, iv: iv, padding: .zero).count, 16)
        XCTAssertEqual(try AESBlockTools.crypt(Data(), key: key, iv: iv, padding: .zero).count, 0)
    }

    func testCTRCounterWidthCarryAndBatchBoundary() throws {
        let key = Data(repeating: 0, count: 16), allFF = Data(repeating: 255, count: 16), input = Data(repeating: 0, count: 32)
        let wide = try AESBlockTools.crypt(input, key: key, iv: allFF, mode: .ctr, padding: .none, ctrWidth: .bits128)
        // After full 128-bit rollover, the next block is AES-128(key=0, plaintext=0), a known AES answer.
        XCTAssertEqual(Data(wide.suffix(16)), try hex("66e94bd4ef8a2c3b884cfa59ca342b2e"))
        let narrow = try AESBlockTools.crypt(input, key: key, iv: allFF, mode: .ctr, padding: .none, ctrWidth: .bits32)
        let retainedPrefix = try hex("ffffffffffffffffffffffff00000000")
        XCTAssertEqual(Data(narrow.suffix(16)), try AESBlockTools.crypt(retainedPrefix, key: key, mode: .ecb, padding: .none))
        XCTAssertNotEqual(wide, narrow)
        let longInput = Data(repeating: 0, count: 65_569)
        let whole = try AESBlockTools.crypt(longInput, key: hex(keys[0]), iv: hex(counter), mode: .ctr, padding: .none)
        let nextCounter = try hex("f0f1f2f3f4f5f6f7f8f9fafbfcfe0eff") // initial + 4096 AES blocks
        let tail = try AESBlockTools.crypt(Data(repeating: 0, count: 33), key: hex(keys[0]), iv: nextCounter, mode: .ctr, padding: .none)
        XCTAssertEqual(Data(whole.suffix(33)), tail)
        XCTAssertEqual(try AESBlockTools.crypt(whole, key: hex(keys[0]), iv: hex(counter), mode: .ctr, padding: .none, decrypt: true), longInput)
    }

    func testInvalidKeysIVAlignmentPaddingAndCiphertext() throws {
        let key = try hex(keys[0]), iv = try hex(iv), block = Data(repeating: 0, count: 16)
        for length in [0, 15, 17, 23, 25, 31, 33] { XCTAssertThrowsError(try AESBlockTools.crypt(block, key: Data(repeating: 0, count: length), iv: iv)) }
        for mode in AESBlockMode.allCases where mode.usesIV {
            for length in [0, 15, 17] { XCTAssertThrowsError(try AESBlockTools.crypt(block, key: key, iv: Data(repeating: 0, count: length), mode: mode, padding: mode.usesPadding ? .pkcs7 : .none)) }
        }
        XCTAssertThrowsError(try AESBlockTools.crypt(block, key: key, iv: iv, mode: .ecb))
        XCTAssertThrowsError(try AESBlockTools.crypt(Data([1]), key: key, iv: iv, padding: .none))
        XCTAssertThrowsError(try AESBlockTools.crypt(Data([1]), key: key, iv: iv, padding: .pkcs7, decrypt: true))
        XCTAssertThrowsError(try AESBlockTools.crypt(Data(), key: key, iv: iv, padding: .pkcs7, decrypt: true))
        for mode in [AESBlockMode.ctr, .cfb, .ofb] { XCTAssertThrowsError(try AESBlockTools.crypt(block, key: key, iv: iv, mode: mode, padding: .pkcs7)) }
        // Ciphertext of 16 zero plaintext bytes has invalid PKCS7 padding, deterministically.
        let encryptedZeros = try AESBlockTools.crypt(block, key: key, iv: iv, padding: .none)
        XCTAssertThrowsError(try AESBlockTools.crypt(encryptedZeros, key: key, iv: iv, padding: .pkcs7, decrypt: true))
        for invalidTail in [Data(repeating: 17, count: 16), Data(repeating: 1, count: 15) + Data([2])] {
            let encrypted = try AESBlockTools.crypt(invalidTail, key: key, iv: iv, padding: .none)
            XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .pkcs7, decrypt: true))
            XCTAssertThrowsError(try AESBlockTools.crypt(encrypted, key: key, iv: iv, padding: .pkcs5, decrypt: true))
        }
        XCTAssertThrowsError(try AESBlockTools.crypt(block, key: key, iv: iv, padding: .pkcs7, originalLength: 16))
        XCTAssertThrowsError(try AESBlockTools.crypt(Data(count: AESBlockTools.inputLimit + 1), key: key, iv: iv))
    }

    func testStreamModesAllowEmptyAndShortDataWithEveryKeySize() throws {
        for key in keys {
            for mode in [AESBlockMode.ctr, .cfb, .ofb] {
                for input in [Data(), Data([0]), Data("设备👩🏽‍💻".utf8)] {
                    let encrypted = try AESBlockTools.crypt(input, key: hex(key), iv: hex(iv), mode: mode, padding: .none)
                    XCTAssertEqual(encrypted.count, input.count)
                    XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: hex(key), iv: hex(iv), mode: mode, padding: .none, decrypt: true), input)
                }
            }
        }
    }

    func testCanceledAESOperationStopsBeforeCryptography() async throws {
        let task = Task.detached { () throws -> Data in
            withUnsafeCurrentTask { $0?.cancel() }
            return try AESBlockTools.crypt(Data([1]), key: Data(repeating: 0, count: 16), iv: Data(repeating: 0, count: 16))
        }
        do { _ = try await task.value; XCTFail("Canceled encryption should throw") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testMaximumPlaintextCanDecryptItsPKCS7PaddingOverhead() throws {
        let input = Data(repeating: 0x61, count: AESBlockTools.inputLimit)
        let key = Data(repeating: 7, count: 16), iv = Data(repeating: 9, count: 16)
        let encrypted = try AESBlockTools.crypt(input, key: key, iv: iv, mode: .cbc, padding: .pkcs7)
        XCTAssertEqual(encrypted.count, AESBlockTools.inputLimit + 16)
        XCTAssertEqual(try AESBlockTools.crypt(encrypted, key: key, iv: iv, mode: .cbc, padding: .pkcs7, decrypt: true), input)
    }
}
