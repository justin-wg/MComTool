import Foundation
import CoreFoundation

public struct SubnetResult: Equatable {
    public let address: UInt32, prefix: Int, network: UInt32, broadcast: UInt32, mask: UInt32
    public var hostCount: UInt64 { prefix >= 31 ? UInt64(1) << (32 - prefix) : (UInt64(1) << (32 - prefix)) - 2 }
    public var firstHost: UInt32 { prefix >= 31 ? network : network + 1 }
    public var lastHost: UInt32 { prefix >= 31 ? broadcast : broadcast - 1 }
    public var report: String {
        "IP 地址       \(NetworkTools.ipString(address))\nCIDR          \(NetworkTools.ipString(address))/\(prefix)\n子网掩码       \(NetworkTools.ipString(mask))\n反掩码         \(NetworkTools.ipString(~mask))\n网络地址       \(NetworkTools.ipString(network))\n广播地址       \(prefix >= 31 ? "不适用（/31 点对点，/32 主机路由）" : NetworkTools.ipString(broadcast))\n首个主机       \(NetworkTools.ipString(firstHost))\n末个主机       \(NetworkTools.ipString(lastHost))\n可用地址数     \(hostCount)\n十进制地址     \(address)\n十六进制       \(String(format: "0x%08X", address))\n二进制         \(String(address, radix: 2).leftPadded(to: 32))"
    }
}

public enum NetworkTools {
    public static func parseIP(_ text: String) throws -> UInt32 {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { throw ToolError.invalid("IPv4 格式为 192.168.1.1") }
        var value: UInt32 = 0
        for part in parts { guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let byte = UInt8(part) else { throw ToolError.invalid("IPv4 每段必须为 0…255") }; value = value << 8 | UInt32(byte) }; return value
    }
    public static func ipString(_ value: UInt32) -> String { [24, 16, 8, 0].map { String((value >> $0) & 255) }.joined(separator: ".") }
    public static func subnet(_ cidr: String) throws -> SubnetResult {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let prefix = Int(parts[1]), (0...32).contains(prefix) else { throw ToolError.invalid("请输入 CIDR，例如 192.168.1.10/24，前缀为 0…32") }
        let address = try parseIP(String(parts[0])); let mask: UInt32 = prefix == 0 ? 0 : UInt32.max << (32 - prefix)
        return SubnetResult(address: address, prefix: prefix, network: address & mask, broadcast: address | ~mask, mask: mask)
    }
    public static func prefix(forMask text: String) throws -> Int {
        let mask = try parseIP(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let inverse = ~mask
        guard inverse & (inverse &+ 1) == 0 else { throw ToolError.invalid("子网掩码必须是连续的 1 后接连续的 0，例如 255.255.255.0") }
        return mask.nonzeroBitCount
    }
    public static func subnet(address: String, mask: String) throws -> SubnetResult {
        let prefix = try prefix(forMask: mask)
        return try subnet("\(address.trimmingCharacters(in: .whitespacesAndNewlines))/\(prefix)")
    }
    public static func addressConvert(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines); let ip: UInt32
        if trimmed.contains(".") { ip = try parseIP(trimmed) }
        else if trimmed.lowercased().hasPrefix("0x"), let value = UInt32(trimmed.dropFirst(2), radix: 16) { ip = value }
        else if let value = UInt32(trimmed) { ip = value }
        else { throw ToolError.invalid("输入 IPv4、无符号十进制或 0x 十六进制地址") }
        return "IPv4       \(ipString(ip))\nDecimal    \(ip)\nHEX        \(String(format: "0x%08X", ip))\nBinary     \(String(ip, radix: 2).leftPadded(to: 32))\n网络序      \(Data([UInt8(ip >> 24), UInt8((ip >> 16) & 255), UInt8((ip >> 8) & 255), UInt8(ip & 255)]).hexString)"
    }
}

public enum TimeTools {
    public static func convert(_ input: String, zoneID: String = "Asia/Shanghai", unit: String = "自动") throws -> String {
        guard let zone = TimeZone(identifier: zoneID) else { throw ToolError.invalid("无效时区，例如 Asia/Shanghai 或 UTC") }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines); var date: Date?
        if trimmed.isEmpty || trimmed.lowercased() == "now" { date = Date() }
        else if let number = Double(trimmed), number.isFinite {
            let divisor: Double = unit == "毫秒" || (unit == "自动" && abs(number) >= 100_000_000_000) ? 1000 : 1
            date = Date(timeIntervalSince1970: number / divisor)
        } else {
            let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; date = iso.date(from: trimmed)
            if date == nil { iso.formatOptions = [.withInternetDateTime]; date = iso.date(from: trimmed) }
            if date == nil {
                for format in ["yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
                    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = format; formatter.isLenient = false
                    if let value = formatter.date(from: trimmed) { date = value; break }
                }
            }
        }
        guard let date, abs(date.timeIntervalSince1970) < 253_402_300_800 else { throw ToolError.invalid("无法解析日期，请用 Unix 时间戳、ISO 8601 或 yyyy-MM-dd HH:mm:ss") }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; iso.timeZone = zone
        let localISO = iso.string(from: date); iso.timeZone = TimeZone(secondsFromGMT: 0)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let iso9075 = formatter.string(from: date); formatter.dateFormat = "EEEE · 'week' ww · 'day' D"
        return "Unix 秒        \(String(format: "%.3f", date.timeIntervalSince1970))\nUnix 毫秒      \(String(format: "%.0f", date.timeIntervalSince1970 * 1000))\nISO 8601 UTC   \(iso.string(from: date))\nISO 8601 本地  \(localISO)\nISO 9075       \(iso9075)\n时区           \(zone.identifier)\nUTC 偏移       \(zone.secondsFromGMT(for: date) / 60) 分钟\n日历           \(formatter.string(from: date))"
    }
    public static func difference(_ start: String, _ end: String) throws -> String {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ text: String) -> Date? { if let n = Double(text), n.isFinite { return Date(timeIntervalSince1970: n) }; if let date = iso.date(from: text) { return date }; let plain = ISO8601DateFormatter(); return plain.date(from: text) }
        guard let first = parse(start), let second = parse(end) else { throw ToolError.invalid("起止时间请使用 Unix 秒或带时区的 ISO 8601") }
        let seconds = second.timeIntervalSince(first)
        return "时间差\n\n\(seconds) 秒\n\(seconds * 1000) 毫秒\n\(seconds / 60) 分钟\n\(seconds / 3600) 小时\n\(seconds / 86400) 天"
    }
}

public enum TextTools {
    public static func statistics(_ text: String) -> String {
        let lines = text.isEmpty ? 0 : text.components(separatedBy: "\n").count
        return "字符（字素）    \(text.count)\nUnicode 标量   \(text.unicodeScalars.count)\nUTF-8 字节     \(text.utf8.count)\nUTF-16 单元    \(text.utf16.count)\n单词 / 词段     \(text.split(whereSeparator: { $0.isWhitespace }).count)\n行数           \(lines)\n非空行         \(text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count)"
    }
    public static func diff(_ old: String, _ new: String) throws -> String {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        guard a.count <= 2000, b.count <= 2000, a.count * b.count <= 1_000_000 else { throw ToolError.invalid("逐行比较上限为 2000 行且行数乘积不超过 100 万，请分段比较") }
        let difference = b.difference(from: a)
        var removed: Set<Int> = [], added: Set<Int> = []
        for change in difference { switch change { case .remove(let offset, _, _): removed.insert(offset); case .insert(let offset, _, _): added.insert(offset) } }
        var output = ["--- 原文本", "+++ 新文本"]; var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count && removed.contains(i) { output.append("- \(a[i])"); i += 1 }
            else if j < b.count && added.contains(j) { output.append("+ \(b[j])"); j += 1 }
            else if i < a.count && j < b.count { output.append("  \(a[i])"); i += 1; j += 1 }
            else if i < a.count { output.append("- \(a[i])"); i += 1 }
            else { output.append("+ \(b[j])"); j += 1 }
        }
        return output.joined(separator: "\n")
    }
    public static func regex(_ text: String, pattern: String, replacement: String?, insensitive: Bool) throws -> String {
        guard text.utf8.count <= 1_000_000, pattern.count <= 2000 else { throw ToolError.invalid("正则输入上限为 1 MB，表达式上限 2000 字符") }
        let regex = try NSRegularExpression(pattern: pattern, options: insensitive ? [.caseInsensitive] : [])
        let range = NSRange(text.startIndex..., in: text)
        var matches: [NSTextCheckingResult] = [], timedOut = false; let start = Date()
        regex.enumerateMatches(in: text, options: [.reportProgress], range: range) { match, _, stop in
            if Date().timeIntervalSince(start) > 2 { timedOut = true; stop.pointee = true; return }
            if let match { matches.append(match) }
        }
        guard !timedOut else { throw ToolError.invalid("正则执行超过 2 秒，请简化表达式或缩小输入") }
        if let replacement {
            let result = NSMutableString(string: text)
            for match in matches.reversed() { result.replaceCharacters(in: match.range, with: regex.replacementString(for: match, in: text, offset: 0, template: replacement)) }
            return result as String
        }
        return "匹配 \(matches.count) 项\n\n" + matches.enumerated().prefix(1000).map { index, match in
            let groups = (0..<match.numberOfRanges).map { group -> String in guard let range = Range(match.range(at: group), in: text) else { return "  $\(group): ⟨未匹配⟩" }; return "  $\(group): \(text[range])" }.joined(separator: "\n")
            return "#\(index + 1) · UTF-16 offset \(match.range.location)\n\(groups)"
        }.joined(separator: "\n\n")
    }
    public static func lines(_ text: String, operation: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        switch operation {
        case "去重": var seen = Set<String>(); return lines.filter { seen.insert($0).inserted }.joined(separator: "\n")
        case "排序": return lines.sorted().joined(separator: "\n")
        case "倒序": return lines.reversed().joined(separator: "\n")
        case "去空行": return lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        case "去首尾空格": return lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case "大写": return text.uppercased()
        case "小写": return text.lowercased()
        default: return text
        }
    }
}

public enum HardwareTools {
    public static func checksum(_ data: Data) -> String {
        var crc: UInt32 = 0xffff_ffff
        for byte in data { crc ^= UInt32(byte); for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 } }
        let sum = data.reduce(UInt8(0)) { $0 &+ $1 }; let xor = data.reduce(UInt8(0), ^)
        return "字节数          \(data.count)\nCRC-16/MODBUS  \(String(format: "%04X", ModbusCRC.checksum(data)))\nCRC 低字节先     \(ModbusCRC.append(to: data).suffix(2).hexString)\nCRC-32/ISO      \(String(format: "%08X", ~crc))\nSUM-8          \(String(format: "%02X", sum))\nXOR-8          \(String(format: "%02X", xor))\nLRC-8          \(String(format: "%02X", UInt8(0) &- sum))\n\n追加 Modbus CRC\n\(ModbusCRC.append(to: data).hexString)"
    }
    public static func number(_ input: String, radix: Int) throws -> String {
        guard [2, 8, 10, 16].contains(radix) else { throw ToolError.invalid("进制为 2、8、10 或 16") }
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "")
        if (radix == 16 && value.lowercased().hasPrefix("0x")) || (radix == 2 && value.lowercased().hasPrefix("0b")) || (radix == 8 && value.lowercased().hasPrefix("0o")) { value = String(value.dropFirst(2)) }
        guard let number = UInt64(value, radix: radix) else { throw ToolError.invalid("请输入当前进制下的 64 位无符号整数") }
        var big = number.bigEndian, little = number.littleEndian
        let be = withUnsafeBytes(of: &big) { Data($0) }; let le = withUnsafeBytes(of: &little) { Data($0) }
        return "BIN    \(String(number, radix: 2))\nOCT    \(String(number, radix: 8))\nDEC    \(number)\nHEX    \(String(number, radix: 16).uppercased())\n\nInt64 补码       \(Int64(bitPattern: number))\n64-bit 大端      \(be.hexString)\n64-bit 小端      \(le.hexString)\n置 1 位数        \(number.nonzeroBitCount)"
    }
}

public extension String {
    func leftPadded(to length: Int) -> String { String(repeating: "0", count: max(0, length - count)) + self }
}
