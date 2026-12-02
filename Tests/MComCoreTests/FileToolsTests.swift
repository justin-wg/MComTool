import XCTest
@testable import MComCore

final class FileToolsTests: XCTestCase {
    private func withFile(_ data: Data, _ action: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MComTool-file-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.bin")
        try data.write(to: url); try action(url)
    }

    func testStreamingHashesUseMultipleChunksAndKnownDigest() throws {
        let data = Data((0..<16387).map { UInt8($0 % 251) })
        try withFile(data) { url in
            for algorithm in FileDigestAlgorithm.allCases {
                var progress: [UInt64] = []
                let result = try FileTools.hashFile(at: url, algorithm: algorithm, chunkSize: 257, progress: { completed, total in
                    XCTAssertEqual(total, UInt64(data.count)); progress.append(completed)
                })
                let expected = try CryptoTools.hash(data, algorithm: algorithm.rawValue).hexString.replacingOccurrences(of: " ", with: "").lowercased()
                XCTAssertEqual(result.digest, expected)
                XCTAssertEqual(result.byteCount, UInt64(data.count))
                XCTAssertEqual(progress.first, 0); XCTAssertEqual(progress.last, UInt64(data.count))
                XCTAssertTrue(zip(progress, progress.dropFirst()).allSatisfy { $0.0 <= $0.1 })
                XCTAssertGreaterThan(progress.count, 2)
            }
        }
        try withFile(Data("hello".utf8)) { url in
            XCTAssertEqual(try FileTools.hashFile(at: url, algorithm: .md5, chunkSize: 2).digest, "5d41402abc4b2a76b9719d911017c592")
        }
    }

    func testEmptyHashesAndInvalidChunkSize() throws {
        try withFile(Data()) { url in
            XCTAssertEqual(try FileTools.hashFile(at: url, algorithm: .sha256).digest, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
            XCTAssertThrowsError(try FileTools.hashFile(at: url, algorithm: .md5, chunkSize: 0)) { XCTAssertEqual($0 as? FileToolsError, .invalidChunkSize) }
            XCTAssertThrowsError(try FileTools.hashFile(at: url, algorithm: .md5, chunkSize: 8 * 1024 * 1024 + 1))
        }
    }

    func testHashCancellationDoesNotReturnPartialDigest() throws {
        try withFile(Data(repeating: 7, count: 4096)) { url in
            var read = 0
            XCTAssertThrowsError(try FileTools.hashFile(at: url, algorithm: .sha256, chunkSize: 512, shouldCancel: { read >= 1024 }) { done, _ in read = Int(done) }) {
                XCTAssertEqual($0 as? FileToolsError, .cancelled)
            }
            XCTAssertEqual(read, 1024)
        }
    }

    func testHashDetectsFileMutation() throws {
        try withFile(Data(repeating: 65, count: 4096)) { url in
            var changed = false
            XCTAssertThrowsError(try FileTools.hashFile(at: url, algorithm: .md5, chunkSize: 512, progress: { done, _ in
                if done == 512 && !changed {
                    changed = true
                    let writer = try! FileHandle(forWritingTo: url)
                    try! writer.seekToEnd(); try! writer.write(contentsOf: Data([1])); try! writer.close()
                }
            })) { XCTAssertEqual($0 as? FileToolsError, .changed) }
        }
    }

    func testHexPageOffsetsASCIIAndLastPartialRow() throws {
        let data = Data((0..<80).map { UInt8($0) })
        try withFile(data) { url in
            let reader = try FileHexReader(url: url)
            XCTAssertEqual(reader.size, 80)
            let page = try reader.read(offset: 32, count: 33)
            XCTAssertEqual(page.data, data.subdata(in: 32..<65))
            XCTAssertEqual(page.rows.map(\.offset), [32, 48, 64])
            XCTAssertEqual(page.rows.map { $0.bytes.count }, [16, 16, 1])
            XCTAssertEqual(page.rows[0].address, "00000020")
            XCTAssertEqual(page.rows[0].ascii, " !\"#$%&'()*+,-./")
            XCTAssertEqual(page.rows.last?.ascii, "@")
            XCTAssertTrue(page.dump.contains("00000040  40"))
            let end = try reader.read(offset: 79, count: 16)
            XCTAssertEqual(end.data, Data([79]))
            XCTAssertTrue(try reader.read(offset: 80, count: 16).data.isEmpty)
        }
    }

    func testEmptyHexAndInvalidRanges() throws {
        try withFile(Data()) { url in
            let reader = try FileHexReader(url: url)
            let page = try reader.read(offset: 0, count: 1024)
            XCTAssertTrue(page.rows.isEmpty); XCTAssertEqual(page.hex, ""); XCTAssertEqual(page.dump, "")
            XCTAssertThrowsError(try reader.read(offset: 1, count: 0))
            XCTAssertThrowsError(try reader.read(offset: UInt64.max, count: 1))
            XCTAssertThrowsError(try reader.read(offset: 0, count: -1))
            XCTAssertThrowsError(try reader.read(offset: 0, count: FileHexReader.maximumRead + 1))
        }
    }

    func testHexRejectsReplacedFileAndDirectories() throws {
        try withFile(Data([1, 2, 3])) { url in
            let reader = try FileHexReader(url: url)
            try Data([1, 2, 3]).write(to: url, options: .atomic)
            XCTAssertThrowsError(try reader.read(offset: 0, count: 3)) { XCTAssertEqual($0 as? FileToolsError, .changed) }
            XCTAssertThrowsError(try FileHexReader(url: url.deletingLastPathComponent())) { XCTAssertEqual($0 as? FileToolsError, .notRegularFile) }
            XCTAssertThrowsError(try FileTools.hashFile(at: url.deletingLastPathComponent(), algorithm: .md5))
        }
    }

    func testDigestNormalizationAndOffsetParsing() throws {
        XCTAssertEqual(try FileTools.normalizedDigest(" 5D41402ABC4B2A76B9719D911017C592 \n", algorithm: .md5), "5d41402abc4b2a76b9719d911017c592")
        XCTAssertThrowsError(try FileTools.normalizedDigest("abcdef", algorithm: .sha256))
        XCTAssertThrowsError(try FileTools.normalizedDigest(String(repeating: "z", count: 32), algorithm: .md5))
        XCTAssertEqual(try FileTools.offset(" 0xFF "), 255); XCTAssertEqual(try FileTools.offset("512"), 512)
        XCTAssertThrowsError(try FileTools.offset("-1")); XCTAssertThrowsError(try FileTools.offset("0xGG"))
        XCTAssertThrowsError(try FileTools.offset("18446744073709551616"))
    }
}
