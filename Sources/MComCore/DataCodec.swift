import Foundation

public enum ToolError: LocalizedError, Equatable {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

public enum DataEncoding: String, CaseIterable, Codable, Identifiable {
    case hex = "HEX", ascii = "ASCII", utf8 = "UTF-8", utf16LE = "UTF-16 LE", latin1 = "Latin-1", base64 = "Base64"
    public var id: String { rawValue }

    public func encode(_ text: String, escapes: Bool = false) throws -> Data {
        if self == .hex {
            let cleaned = text.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
                .filter { !$0.isWhitespace && $0 != "," && $0 != ":" && $0 != "-" }
            guard cleaned.count % 2 == 0 else { throw ToolError.invalid("HEX 必须由完整的字节组成，例如 01 03 00 FF") }
            var result = Data(); var index = cleaned.startIndex
            while index < cleaned.endIndex {
                let next = cleaned.index(index, offsetBy: 2)
                guard let byte = UInt8(cleaned[index..<next], radix: 16) else { throw ToolError.invalid("HEX 包含非法字符") }
                result.append(byte); index = next
            }
            return result
        }
        if self == .base64 {
            guard let data = Data(base64Encoded: text.filter { !$0.isWhitespace }) else { throw ToolError.invalid("Base64 格式不正确") }
            return data
        }
        let value = escapes ? try Self.unescape(text) : text
        let encoding: String.Encoding
        switch self { case .ascii: encoding = .ascii; case .utf16LE: encoding = .utf16LittleEndian; case .latin1: encoding = .isoLatin1; default: encoding = .utf8 }
        guard let data = value.data(using: encoding, allowLossyConversion: false) else { throw ToolError.invalid("内容不能用 \(rawValue) 编码，请切换到 UTF-8 或 HEX") }
        return data
    }

    public func decode(_ data: Data) -> String {
        switch self {
        case .hex: return data.hexString
        case .base64: return data.base64EncodedString()
        case .utf8: return String(decoding: data, as: UTF8.self)
        case .utf16LE: return String(data: data, encoding: .utf16LittleEndian) ?? "⟨无效 UTF-16⟩ \(data.hexString)"
        case .latin1: return String(data: data, encoding: .isoLatin1) ?? data.hexString
        case .ascii: return data.map { byte in
            switch byte { case 9: return "\t"; case 10: return "\n"; case 13: return "\r"; case 32...126: return String(UnicodeScalar(byte)); default: return String(format: "\\x%02X", byte) }
        }.joined()
        }
    }

    private static func unescape(_ text: String) throws -> String {
        var result = ""; var iterator = text.makeIterator()
        while let char = iterator.next() {
            guard char == "\\" else { result.append(char); continue }
            guard let next = iterator.next() else { throw ToolError.invalid("转义序列不能以反斜杠结尾") }
            switch next {
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "0": result.append("\0")
            case "\\": result.append("\\")
            default: throw ToolError.invalid("未知转义序列 \\\(next)，支持 \\r、\\n、\\t、\\0、\\\\；任意字节请用 HEX")
            }
        }
        return result
    }
}

public enum LineEnding: String, CaseIterable, Codable, Identifiable {
    case none = "无", lf = "LF", cr = "CR", crlf = "CRLF"
    public var id: String { rawValue }
    public var text: String { switch self { case .none: return ""; case .lf: return "\n"; case .cr: return "\r"; case .crlf: return "\r\n" } }
    public var data: Data { Data(text.utf8) }
    public func data(for encoding: DataEncoding) -> Data { encoding == .utf16LE ? (text.data(using: .utf16LittleEndian) ?? Data()) : data }
}

public extension Data {
    var hexString: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
    mutating func appendBE(_ value: UInt16) { append(UInt8(value >> 8)); append(UInt8(value & 0xff)) }
    func uint16BE(at index: Int) -> UInt16 { UInt16(self[startIndex + index]) << 8 | UInt16(self[startIndex + index + 1]) }
}
