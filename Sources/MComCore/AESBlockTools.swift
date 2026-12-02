import Foundation
import CommonCrypto

public enum AESBlockMode: String, CaseIterable, Identifiable, Sendable {
    case cbc = "CBC", ecb = "ECB", ctr = "CTR", cfb = "CFB128", ofb = "OFB"
    public var id: String { rawValue }
    public var usesPadding: Bool { self == .cbc || self == .ecb }
    public var usesIV: Bool { self != .ecb }
    fileprivate var ccMode: CCMode {
        switch self { case .cbc: return CCMode(kCCModeCBC); case .ecb: return CCMode(kCCModeECB); case .ctr: return CCMode(kCCModeCTR); case .cfb: return CCMode(kCCModeCFB); case .ofb: return CCMode(kCCModeOFB) }
    }
}

public enum AESBlockPadding: String, CaseIterable, Identifiable, Sendable {
    case pkcs7 = "PKCS7", pkcs5 = "PKCS5 · AES 兼容 PKCS7", none = "NoPadding", zero = "ZeroPadding"
    public var id: String { rawValue }
    fileprivate var ccPadding: CCPadding { self == .pkcs7 || self == .pkcs5 ? CCPadding(ccPKCS7Padding) : CCPadding(ccNoPadding) }
}

public enum AESCTRWidth: String, CaseIterable, Identifiable, Sendable {
    case bits128 = "128 位大端计数", bits32 = "低 32 位大端计数"
    public var id: String { rawValue }
}

/// Raw AES confidentiality modes. IV is always supplied separately and never prepended to output.
/// CommonCrypto handles AES / CBC / ECB / CFB128 / OFB and PKCS7 padding. CTR uses batched AES-ECB
/// keystream blocks to make the counter width explicit, rather than depend on an implicit SDK width.
/// Reference: NIST SP 800-38A §§6 / Appendix B / F, and Apple's CommonCryptor.h / CCCryptor manual.
public enum AESBlockTools {
    public static let inputLimit = 16 * 1024 * 1024
    public static let blockSize = 16

    public static func crypt(_ data: Data, key: Data, iv: Data = Data(), mode: AESBlockMode = .cbc,
                             padding: AESBlockPadding = .pkcs7, decrypt: Bool = false,
                             ctrWidth: AESCTRWidth = .bits128, originalLength: Int? = nil) throws -> Data {
        try Task.checkCancellation()
        let paddingOverhead = decrypt && mode.usesPadding && (padding == .pkcs7 || padding == .pkcs5) ? blockSize : 0
        guard data.count <= inputLimit + paddingOverhead else { throw ToolError.invalid("AES 输入上限为 16 MiB（解密允许填充开销）") }
        guard [16, 24, 32].contains(key.count) else { throw ToolError.invalid("AES 密钥必须是 16、24 或 32 字节") }
        if mode.usesIV { guard iv.count == blockSize else { throw ToolError.invalid("\(mode.rawValue) IV / 初始计数块必须恰好为 16 字节") } }
        else { guard iv.isEmpty else { throw ToolError.invalid("ECB 不使用 IV，请留空") } }
        guard mode.usesPadding || padding == .none else { throw ToolError.invalid("CTR / CFB128 / OFB 使用 NoPadding，可处理任意字节长度") }
        guard originalLength == nil || padding == .zero && decrypt else { throw ToolError.invalid("原始字节长度仅用于 ZeroPadding 解密") }
        if mode.usesPadding {
            if decrypt || padding == .none { guard data.count % blockSize == 0 else { throw ToolError.invalid("CBC / ECB 密文及 NoPadding 输入长度必须是 16 字节的整数倍") } }
            if decrypt && (padding == .pkcs7 || padding == .pkcs5) { guard !data.isEmpty else { throw ToolError.invalid("PKCS7 密文不能为空") } }
        }
        if mode == .ctr { return try counterCrypt(data, key: key, iv: iv, width: ctrWidth) }
        var input = data
        if !decrypt && padding == .zero && input.count % blockSize != 0 { input.append(contentsOf: repeatElement(UInt8(0), count: blockSize - input.count % blockSize)) }
        var output = try commonCrypt(input, key: key, iv: iv, mode: mode, padding: padding, decrypt: decrypt)
        if decrypt && padding == .zero, let originalLength {
            guard originalLength >= 0, originalLength <= output.count,
                  output.count - originalLength < blockSize,
                  (originalLength == 0 ? 0 : ((originalLength + blockSize - 1) / blockSize) * blockSize) == output.count else {
                throw ToolError.invalid("原始字节长度与 ZeroPadding 密文长度不匹配")
            }
            guard output.suffix(output.count - originalLength).allSatisfy({ $0 == 0 }) else { throw ToolError.invalid("指定原始长度之后的数据不是全零填充") }
            output = Data(output.prefix(originalLength))
        }
        try Task.checkCancellation()
        if decrypt { guard output.count <= inputLimit else { throw ToolError.invalid("AES 解密结果超过 16 MiB") } }
        return output
    }

    private static func commonCrypt(_ data: Data, key: Data, iv: Data, mode: AESBlockMode, padding: AESBlockPadding, decrypt: Bool) throws -> Data {
        try Task.checkCancellation()
        var reference: CCCryptorRef?
        // Some CommonCrypto releases accept a zero PKCS7 pad byte. Decrypt raw blocks
        // and validate the complete trailing padding ourselves before releasing plaintext.
        let strictUnpad = decrypt && (padding == .pkcs7 || padding == .pkcs5)
        let creation = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(CCOperation(decrypt ? kCCDecrypt : kCCEncrypt), mode.ccMode, CCAlgorithm(kCCAlgorithmAES), strictUnpad ? CCPadding(ccNoPadding) : padding.ccPadding,
                                        mode.usesIV ? ivBytes.baseAddress : nil, keyBytes.baseAddress, key.count, nil, 0, 0, 0, &reference)
            }
        }
        guard creation == kCCSuccess, let reference else { throw cryptoError(creation) }
        defer { CCCryptorRelease(reference) }
        let capacity = data.count + blockSize
        var output = Data(count: capacity), moved = 0, finalized = 0
        if !data.isEmpty {
            let status = data.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { destination in
                    CCCryptorUpdate(reference, input.baseAddress, data.count, destination.baseAddress, capacity, &moved)
                }
            }
            guard status == kCCSuccess else { throw cryptoError(status) }
        }
        try Task.checkCancellation()
        let status = output.withUnsafeMutableBytes { destination in
            CCCryptorFinal(reference, destination.baseAddress!.advanced(by: moved), capacity - moved, &finalized)
        }
        guard status == kCCSuccess else { throw cryptoError(status) }
        output.count = moved + finalized
        if strictUnpad {
            guard let last = output.last, last > 0, last <= blockSize, output.count >= Int(last),
                  output.suffix(Int(last)).allSatisfy({ $0 == last }) else { throw cryptoError(CCCryptorStatus(kCCDecodeError)) }
            output.removeLast(Int(last))
        }
        try Task.checkCancellation()
        return output
    }

    private static func counterCrypt(_ data: Data, key: Data, iv: Data, width: AESCTRWidth) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var counter = Array(iv)
        let firstIncrementedByte = width == .bits32 ? 12 : 0
        let count = data.count
        var result = Data(count: count)
        try data.withUnsafeBytes { rawInput in
            let input = rawInput.bindMemory(to: UInt8.self)
            try result.withUnsafeMutableBytes { rawOutput in
                let output = rawOutput.bindMemory(to: UInt8.self)
                for offset in stride(from: 0, to: count, by: 65_536) {
                    try Task.checkCancellation()
                    let length = min(65_536, count - offset), blocks = (length + blockSize - 1) / blockSize
                    var counters = Data(count: blocks * blockSize)
                    counters.withUnsafeMutableBytes { rawCounters in
                        let bytes = rawCounters.bindMemory(to: UInt8.self)
                        for block in 0..<blocks {
                            for index in 0..<blockSize { bytes[block * blockSize + index] = counter[index] }
                            // NIST Appendix B: increment only the selected m least-significant bits,
                            // modulo 2^m. For 32 bits, the upper 96 bits remain unchanged on rollover.
                            for index in stride(from: blockSize - 1, through: firstIncrementedByte, by: -1) {
                                counter[index] &+= 1
                                if counter[index] != 0 { break }
                            }
                        }
                    }
                    let encryptedCounters = try commonCrypt(counters, key: key, iv: Data(), mode: .ecb, padding: .none, decrypt: false)
                    encryptedCounters.withUnsafeBytes { rawStream in
                        let stream = rawStream.bindMemory(to: UInt8.self)
                        for index in 0..<length { output[offset + index] = input[offset + index] ^ stream[index] }
                    }
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func cryptoError(_ status: CCCryptorStatus) -> ToolError {
        switch status {
        case CCCryptorStatus(kCCDecodeError): return .invalid("AES 解密失败：密钥、IV、密文或 PKCS7 填充不匹配")
        case CCCryptorStatus(kCCAlignmentError): return .invalid("AES 数据长度没有按 16 字节块对齐")
        case CCCryptorStatus(kCCParamError): return .invalid("AES 模式或参数不被系统加密库接受")
        case CCCryptorStatus(kCCUnimplemented): return .invalid("当前系统加密库不支持此 AES 模式")
        default: return .invalid("系统 AES 操作失败（CommonCrypto \(status)）")
        }
    }
}
