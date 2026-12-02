import Foundation
import CryptoKit
import Security

public enum CryptoTools {
    public static let hashAlgorithms = ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512", "HMAC-SHA256", "HMAC-SHA512"]
    public static func hash(_ data: Data, algorithm: String, key: Data = Data()) throws -> Data {
        switch algorithm {
        case "MD5": return Data(Insecure.MD5.hash(data: data))
        case "SHA-1": return Data(Insecure.SHA1.hash(data: data))
        case "SHA-256": return Data(SHA256.hash(data: data))
        case "SHA-384": return Data(SHA384.hash(data: data))
        case "SHA-512": return Data(SHA512.hash(data: data))
        case "HMAC-SHA256": return Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        case "HMAC-SHA512": return Data(HMAC<SHA512>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        default: throw ToolError.invalid("不支持的哈希算法")
        }
    }
    public static func aes(_ data: Data, key: Data, decrypt: Bool, aad: Data = Data()) throws -> Data {
        guard [16, 24, 32].contains(key.count) else { throw ToolError.invalid("AES 密钥必须是 16、24 或 32 字节（HEX 为 32、48 或 64 个字符）") }
        let key = SymmetricKey(data: key)
        if decrypt { return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: aad) }
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: aad).combined else { throw ToolError.invalid("AES 加密失败") }
        return combined
    }
    public static func randomBytes(_ count: Int) throws -> Data {
        guard (1...65536).contains(count) else { throw ToolError.invalid("随机字节数量为 1…65536") }
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw ToolError.invalid("系统随机数生成失败") }
        return Data(bytes)
    }
    public static func generateRSA(bits: Int = 2048) throws -> (privatePEM: String, publicPEM: String) {
        guard [2048, 3072, 4096].contains(bits) else { throw ToolError.invalid("RSA 位数为 2048、3072 或 4096") }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary, &error), let publicKey = SecKeyCopyPublicKey(key) else { throw securityError(error) }
        guard let privateData = SecKeyCopyExternalRepresentation(key, &error), let publicData = SecKeyCopyExternalRepresentation(publicKey, &error) else { throw securityError(error) }
        return (pem(privateData as Data, label: "RSA PRIVATE KEY"), pem(publicData as Data, label: "RSA PUBLIC KEY"))
    }
    public static func rsa(_ data: Data, pem: String, operation: String, signature: Data = Data()) throws -> Data {
        let isPrivate = operation == "解密" || operation == "签名"
        let key = try importRSA(pem, privateKey: isPrivate); var error: Unmanaged<CFError>?
        let output: CFData?
        switch operation {
        case "加密": output = SecKeyCreateEncryptedData(key, .rsaEncryptionOAEPSHA256, data as CFData, &error)
        case "解密": output = SecKeyCreateDecryptedData(key, .rsaEncryptionOAEPSHA256, data as CFData, &error)
        case "签名": output = SecKeyCreateSignature(key, .rsaSignatureMessagePSSSHA256, data as CFData, &error)
        case "验签":
            let valid = SecKeyVerifySignature(key, .rsaSignatureMessagePSSSHA256, data as CFData, signature as CFData, &error)
            guard valid else { throw securityError(error) }; return Data("签名有效（RSA-PSS / SHA-256）".utf8)
        default: throw ToolError.invalid("不支持的 RSA 操作")
        }
        guard let output else { throw securityError(error) }; return output as Data
    }
    public static func importRSA(_ pem: String, privateKey: Bool) throws -> SecKey {
        let lines = pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard var bytes = Data(base64Encoded: lines.filter { !$0.isWhitespace }) else { throw ToolError.invalid("RSA PEM / Base64 格式错误") }
        if pem.contains("BEGIN PUBLIC KEY") {
            var root = try DERReader(bytes).sequence(); _ = try root.read(tag: 0x30); let bits = try root.read(tag: 0x03)
            guard bits.first == 0 else { throw ToolError.invalid("SPKI BIT STRING 格式错误") }; bytes = Data(bits.dropFirst())
        } else if pem.contains("BEGIN PRIVATE KEY") {
            var root = try DERReader(bytes).sequence(); _ = try root.read(tag: 0x02); _ = try root.read(tag: 0x30); bytes = try root.read(tag: 0x04)
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(bytes as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: privateKey ? kSecAttrKeyClassPrivate : kSecAttrKeyClassPublic] as CFDictionary, &error) else { throw securityError(error) }
        return key
    }
    private static func pem(_ data: Data, label: String) -> String {
        let raw = Array(data.base64EncodedString()); let lines = stride(from: 0, to: raw.count, by: 64).map { String(raw[$0..<min($0 + 64, raw.count)]) }.joined(separator: "\n")
        return "-----BEGIN \(label)-----\n\(lines)\n-----END \(label)-----"
    }
    private static func securityError(_ error: Unmanaged<CFError>?) -> ToolError { .invalid(error.map { ($0.takeRetainedValue() as Error).localizedDescription } ?? "系统加密操作失败") }
}

private struct DERReader {
    let data: Data; var offset = 0
    init(_ data: Data) { self.data = data }
    func sequence() throws -> DERReader { var reader = self; return DERReader(try reader.read(tag: 0x30)) }
    mutating func read(tag: UInt8) throws -> Data {
        guard offset + 2 <= data.count, data[offset] == tag else { throw ToolError.invalid("RSA DER 结构不正确") }; offset += 1
        var length = Int(data[offset]); offset += 1
        if length & 128 != 0 {
            let count = length & 127; guard count > 0, count <= 4, offset + count <= data.count else { throw ToolError.invalid("DER 长度不正确") }
            length = 0; for _ in 0..<count { length = length * 256 + Int(data[offset]); offset += 1 }
        }
        guard offset + length <= data.count else { throw ToolError.invalid("DER 数据不完整") }
        defer { offset += length }; return Data(data[offset..<(offset + length)])
    }
}
