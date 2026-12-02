import Foundation
import CryptoKit
import Darwin

public enum FileDigestAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha384 = "SHA-384", sha512 = "SHA-512"
    public var id: String { rawValue }
    public var hexLength: Int {
        switch self { case .md5: return 32; case .sha1: return 40; case .sha256: return 64; case .sha384: return 96; case .sha512: return 128 }
    }
}

public enum FileToolsError: LocalizedError, Equatable {
    case notRegularFile, changed, cancelled, invalidRange, invalidChunkSize, invalidDigest
    public var errorDescription: String? {
        switch self {
        case .notRegularFile: return "请选择普通文件，目录或设备文件不支持读取。"
        case .changed: return "文件在读取过程中已修改或被替换，请重新打开后再试。"
        case .cancelled: return "已取消"
        case .invalidRange: return "字节范围超出文件边界，或超过单次读取上限。"
        case .invalidChunkSize: return "读取块大小必须介于 1 字节与 8 MiB 之间。"
        case .invalidDigest: return "摘要必须是所选算法对应长度的 HEX 字符串。"
        }
    }
}

public struct FileHashResult: Sendable {
    public let algorithm: FileDigestAlgorithm
    public let byteCount: UInt64
    public let digest: String
}

/// Reads the same open file descriptor throughout hashing, bounded to one chunk in memory.
public enum FileTools {
    public static func hashFile(at url: URL, algorithm: FileDigestAlgorithm, chunkSize: Int = 1024 * 1024,
                                shouldCancel: () -> Bool = { false },
                                progress: (UInt64, UInt64) -> Void = { _, _ in }) throws -> FileHashResult {
        guard (1...8 * 1024 * 1024).contains(chunkSize) else { throw FileToolsError.invalidChunkSize }
        let handle = try FileSnapshot.openRegular(url)
        defer { try? handle.close() }
        let initial = try FileSnapshot(handle: handle)
        var hasher = IncrementalDigest(algorithm)
        var count: UInt64 = 0
        progress(0, initial.size)
        while true {
            if shouldCancel() { throw FileToolsError.cancelled }
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            guard UInt64(chunk.count) <= initial.size - min(count, initial.size) else { throw FileToolsError.changed }
            hasher.update(chunk)
            count += UInt64(chunk.count)
            progress(count, initial.size)
        }
        if shouldCancel() { throw FileToolsError.cancelled }
        guard count == initial.size else { throw FileToolsError.changed }
        try initial.verify(handle: handle, url: url)
        return FileHashResult(algorithm: algorithm, byteCount: count, digest: hasher.finish())
    }

    public static func normalizedDigest(_ value: String, algorithm: FileDigestAlgorithm) throws -> String {
        let result = value.filter { !$0.isWhitespace }.lowercased()
        guard result.count == algorithm.hexLength,
              result.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw FileToolsError.invalidDigest }
        return result
    }

    public static func offset(_ input: String) throws -> UInt64 {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: UInt64?
        if raw.lowercased().hasPrefix("0x") { value = UInt64(raw.dropFirst(2), radix: 16) }
        else { value = UInt64(raw, radix: 10) }
        guard let value else { throw FileToolsError.invalidRange }; return value
    }
}

public struct FileHexRow: Identifiable, Sendable {
    public var id: UInt64 { offset }
    public let offset: UInt64
    public let bytes: [UInt8]
    public var address: String { String(format: "%08llX", offset) }
    public var hex: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var ascii: String { String(bytes.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." }) }
}

public struct FileHexPage: Sendable {
    public let offset: UInt64
    public let data: Data
    public var rows: [FileHexRow] {
        stride(from: 0, to: data.count, by: 16).map { start in
            FileHexRow(offset: offset + UInt64(start), bytes: Array(data[start..<min(start + 16, data.count)]))
        }
    }
    public var hex: String { data.map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var dump: String { rows.map { "\($0.address)  \($0.hex.padding(toLength: 47, withPad: " ", startingAt: 0))  |\($0.ascii)|" }.joined(separator: "\n") }
}

/// Reopens only the requested bounded range and verifies file identity on every read.
public final class FileHexReader: @unchecked Sendable {
    public let url: URL
    public var size: UInt64 { snapshot.size }
    public static let maximumRead = 1024 * 1024
    private let snapshot: FileSnapshot

    public init(url: URL) throws {
        self.url = url
        let handle = try FileSnapshot.openRegular(url)
        defer { try? handle.close() }
        snapshot = try FileSnapshot(handle: handle)
    }

    public func read(offset: UInt64, count: Int) throws -> FileHexPage {
        guard offset <= size, (0...Self.maximumRead).contains(count) else { throw FileToolsError.invalidRange }
        let handle = try FileSnapshot.openRegular(url)
        defer { try? handle.close() }
        try snapshot.verify(handle: handle, url: url)
        let amount = Int(min(UInt64(count), size - offset))
        try handle.seek(toOffset: offset)
        var data = Data()
        // FileHandle may return fewer bytes without reaching EOF.
        while data.count < amount {
            guard let part = try handle.read(upToCount: amount - data.count), !part.isEmpty else { throw FileToolsError.changed }
            data.append(part)
        }
        try snapshot.verify(handle: handle, url: url)
        return FileHexPage(offset: offset, data: data)
    }
}

private struct FileSnapshot: Equatable, Sendable {
    let size: UInt64
    let device: dev_t
    let inode: ino_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    static func openRegular(_ url: URL) throws -> FileHandle {
        // O_NONBLOCK avoids waiting on a FIFO before fstat can reject it.
        let descriptor = url.path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { _ = try FileSnapshot(handle: handle); return handle }
        catch { try? handle.close(); throw error }
    }
    init(handle: FileHandle) throws {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_size >= 0 else { throw FileToolsError.notRegularFile }
        size = UInt64(info.st_size); device = info.st_dev; inode = info.st_ino
        modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec; changedNanoseconds = info.st_ctimespec.tv_nsec
    }
    func verify(handle: FileHandle, url: URL) throws {
        guard try FileSnapshot(handle: handle) == self else { throw FileToolsError.changed }
        let current = try Self.openRegular(url)
        defer { try? current.close() }
        guard try FileSnapshot(handle: current) == self else { throw FileToolsError.changed }
    }
}

private enum IncrementalDigest {
    case md5(Insecure.MD5), sha1(Insecure.SHA1), sha256(SHA256), sha384(SHA384), sha512(SHA512)
    init(_ algorithm: FileDigestAlgorithm) {
        switch algorithm { case .md5: self = .md5(Insecure.MD5()); case .sha1: self = .sha1(Insecure.SHA1()); case .sha256: self = .sha256(SHA256()); case .sha384: self = .sha384(SHA384()); case .sha512: self = .sha512(SHA512()) }
    }
    mutating func update(_ data: Data) {
        switch self {
        case .md5(var value): value.update(data: data); self = .md5(value)
        case .sha1(var value): value.update(data: data); self = .sha1(value)
        case .sha256(var value): value.update(data: data); self = .sha256(value)
        case .sha384(var value): value.update(data: data); self = .sha384(value)
        case .sha512(var value): value.update(data: data); self = .sha512(value)
        }
    }
    func finish() -> String {
        let bytes: [UInt8]
        switch self {
        case .md5(let value): bytes = Array(value.finalize())
        case .sha1(let value): bytes = Array(value.finalize())
        case .sha256(let value): bytes = Array(value.finalize())
        case .sha384(let value): bytes = Array(value.finalize())
        case .sha512(let value): bytes = Array(value.finalize())
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
