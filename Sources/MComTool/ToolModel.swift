import SwiftUI
import MComCore

struct ToolInput {
    var tool: DeveloperTool, input: String, secondary: String, key: String, auxiliary: String, algorithm: String, operation: String
    var source: DataEncoding, target: DataEncoding, keyEncoding: DataEncoding, from: DocumentFormat, to: DocumentFormat
    var compact: Bool, flag: Bool, count: String, radix: Int
}

@MainActor
final class ToolModel: ObservableObject {
    let tool: DeveloperTool
    @Published var input = ""
    @Published var secondary = ""
    @Published var key = ""
    @Published var auxiliary = ""
    @Published var output = ""
    @Published var diffResult: TextDiffResult?
    @Published var error: String?
    @Published var algorithm = "SHA-256"
    @Published var operation = "加密"
    @Published var count = "16"
    @Published var radix = 10
    @Published var source: DataEncoding = .utf8
    @Published var target: DataEncoding = .hex
    @Published var keyEncoding: DataEncoding = .utf8
    @Published var from: DocumentFormat = .json
    @Published var to: DocumentFormat = .json
    @Published var compact = false
    @Published var flag = false
    @Published var busy = false
    @Published var publicPEM = ""
    @Published var privatePEM = ""
    init(tool: DeveloperTool) { self.tool = tool; example() }
    func example() {
        switch tool {
        case .hash: input = "Hello, MComTool!"
        case .aes: input = "Hello, MComTool!"; key = ""; keyEncoding = .hex; target = .base64; auxiliary = ""; operation = "加密"
        case .rsa: input = "Hello, MComTool!"; target = .base64
        case .encoding: input = "你好，MComTool！"; target = .hex
        case .random: count = "32"; operation = "随机字节"; auxiliary = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#$%&*"
        case .formatter: input = "{\n  \"device\": {\n    \"name\": \"sensor-01\",\n    \"enabled\": true,\n    \"registers\": [100, 200, 300]\n  }\n}"
        case .jsonPointer: input = "{\"users\":[{\"name\":\"Alice\",\"role\":\"developer\"}]}"; auxiliary = "/users/0/name"
        case .date: input = "now"; auxiliary = "Asia/Shanghai"; operation = "自动"
        case .duration: input = "2026-10-03T08:00:00+08:00"; secondary = "2026-10-03T10:30:00+08:00"
        case .status: input = ""; flag = false; output = WebTools.status("")
        case .url: input = "https://example.com/api/devices?page=1&name=sensor%20A#result"; operation = "解析"
        case .jwt: input = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkFsaWNlIn0.signature"
        case .html: input = "<div class=\"message\">Hello & world</div>"; operation = "转义"
        case .subnet: input = "192.168.1.10/24"; auxiliary = "255.255.255.0"; operation = "CIDR"
        case .address: input = "192.168.1.10"
        case .diff: input = "name: sensor-01\nstatus: offline\nrate: 9600"; secondary = "name: sensor-01\nstatus: online\nrate: 115200\nprotocol: modbus"
        case .statistics: input = "Hello, developer!\n你好，开发者。"
        case .lines: input = "banana\napple\nbanana\norange"; operation = "去重"
        case .regex: input = "Device sensor-01: 192.168.1.10\nDevice sensor-02: 192.168.1.11"; auxiliary = "(\\d{1,3}\\.){3}\\d{1,3}"; operation = "匹配"
        case .checksum: source = .hex; input = "01 03 00 00 00 0A"
        case .number: input = "65535"
        case .uuid: count = "5"; flag = false
        default: break
        }
    }
    func run() {
        if tool == .status { output = WebTools.status(input, includeAll: flag); error = nil; return }
        guard !busy else { return }; busy = true; error = nil
        let snapshot = ToolInput(tool: tool, input: input, secondary: secondary, key: key, auxiliary: auxiliary, algorithm: algorithm, operation: operation, source: source, target: target, keyEncoding: keyEncoding, from: from, to: to, compact: compact, flag: flag, count: count, radix: radix)
        if tool == .diff {
            let original = input, revised = secondary
            Task {
                do {
                    let (result, patch) = try await Task.detached(priority: .userInitiated) {
                        let result = try TextDiff.compare(original, revised)
                        return (result, result.patch)
                    }.value
                    diffResult = result; output = patch
                } catch { self.error = error.localizedDescription }
                busy = false
            }
            return
        }
        Task {
            do { output = try await Task.detached(priority: .userInitiated) { try ToolRunner.execute(snapshot) }.value }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func generateRSA() {
        guard !busy else { return }; busy = true; error = nil; let bits = Int(count) ?? 2048
        Task { do { let keys = try await Task.detached { try CryptoTools.generateRSA(bits: bits) }.value; privatePEM = keys.privatePEM; publicPEM = keys.publicPEM; secondary = operation == "解密" || operation == "签名" ? keys.privatePEM : keys.publicPEM; output = keys.publicPEM } catch { self.error = error.localizedDescription }; busy = false }
    }
    func randomKey() { do { key = try CryptoTools.randomBytes(32).hexString.replacingOccurrences(of: " ", with: ""); keyEncoding = .hex } catch { self.error = error.localizedDescription } }
    func importInput() {
        do {
            guard let data = try FileActions.open() else { return }
            if tool == .encoding || tool == .hash || tool == .checksum || tool == .aes { input = source.decode(data) }
            else { guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("文件不是 UTF-8 文本，请先用编码转换工具处理") }; input = text }
        } catch { self.error = error.localizedDescription }
    }
    func saveOutput() { do { try FileActions.save(Data(output.utf8), name: "\(tool.rawValue)-result.txt") } catch { self.error = error.localizedDescription } }
}

enum ToolRunner {
    static func execute(_ p: ToolInput) throws -> String {
        guard p.input.utf8.count + p.secondary.utf8.count <= 8 * 1024 * 1024 else { throw ToolError.invalid("输入总量超过 8 MB") }
        switch p.tool {
        case .hash: return p.target.decode(try CryptoTools.hash(p.source.encode(p.input), algorithm: p.algorithm, key: p.keyEncoding.encode(p.key)))
        case .aes: return p.target.decode(try CryptoTools.aes(p.source.encode(p.input), key: p.keyEncoding.encode(p.key), decrypt: p.operation == "解密", aad: Data(p.auxiliary.utf8)))
        case .rsa:
            let result = try CryptoTools.rsa(p.source.encode(p.input), pem: p.secondary, operation: p.operation, signature: DataEncoding.base64.encode(p.auxiliary))
            return p.operation == "验签" ? DataEncoding.utf8.decode(result) : p.target.decode(result)
        case .encoding: return p.target.decode(try p.source.encode(p.input))
        case .random:
            guard let count = Int(p.count), (1...4096).contains(count) else { throw ToolError.invalid("数量为 1…4096") }
            if p.operation != "密码" { return p.target.decode(try CryptoTools.randomBytes(count)) }
            let alphabet = Array(Set(p.auxiliary)).sorted(); guard (2...128).contains(alphabet.count) else { throw ToolError.invalid("字符集应有 2…128 个不同字符") }
            let limit = 256 - 256 % alphabet.count; var result = ""
            while result.count < count { for byte in try CryptoTools.randomBytes(256) where Int(byte) < limit { result.append(alphabet[Int(byte) % alphabet.count]); if result.count == count { break } } }; return result
        case .formatter: return try FormatTools.convert(p.input, from: p.from, to: p.to, compact: p.compact)
        case .jsonPointer: return try WebTools.jsonPointer(p.input, pointer: p.auxiliary)
        case .date: return try TimeTools.convert(p.input, zoneID: p.auxiliary, unit: p.operation)
        case .duration: return try TimeTools.difference(p.input.trimmingCharacters(in: .whitespacesAndNewlines), p.secondary.trimmingCharacters(in: .whitespacesAndNewlines))
        case .status: return WebTools.status(p.input, includeAll: p.flag)
        case .url:
            if p.operation == "解析" { return try WebTools.urlInfo(p.input) }
            if p.operation == "编码" { var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~"); guard let text = p.input.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ToolError.invalid("URL 编码失败") }; return text }
            guard let text = p.input.removingPercentEncoding else { throw ToolError.invalid("百分号编码不正确") }; return text
        case .jwt: return try WebTools.jwt(p.input)
        case .html: return p.operation == "转义" ? WebTools.escapeHTML(p.input) : WebTools.unescapeHTML(p.input)
        case .subnet:
            if p.operation == "子网掩码" { return try NetworkTools.subnet(address: p.input, mask: p.auxiliary).report }
            return try NetworkTools.subnet(p.input.trimmingCharacters(in: .whitespacesAndNewlines)).report
        case .address: return try NetworkTools.addressConvert(p.input)
        case .diff: return try TextTools.diff(p.input, p.secondary)
        case .statistics: return TextTools.statistics(p.input)
        case .lines: return TextTools.lines(p.input, operation: p.operation)
        case .regex: return try TextTools.regex(p.input, pattern: p.auxiliary, replacement: p.operation == "替换" ? p.secondary : nil, insensitive: p.flag)
        case .checksum: return HardwareTools.checksum(try p.source.encode(p.input))
        case .number: return try HardwareTools.number(p.input, radix: p.radix)
        case .uuid:
            guard let count = Int(p.count), (1...1000).contains(count) else { throw ToolError.invalid("UUID 数量为 1…1000") }; return (0..<count).map { _ in p.flag ? UUID().uuidString.uppercased() : UUID().uuidString.lowercased() }.joined(separator: "\n")
        default: return ""
        }
    }
}
