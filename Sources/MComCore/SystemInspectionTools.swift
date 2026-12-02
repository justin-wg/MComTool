import Foundation
import Security

public struct NetworkProcessEntry: Identifiable, Equatable {
    public let pid: Int
    public let command: String
    public let user: String
    public let descriptor: String
    public let family: String
    public let protocolName: String
    public let localAddress: String
    public let remoteAddress: String
    public let state: String
    public var id: String { "\(pid):\(descriptor):\(protocolName):\(localAddress):\(remoteAddress)" }
    public var localPort: String { Self.port(in: localAddress) }
    public var remotePort: String { Self.port(in: remoteAddress) }
    private static func port(in address: String) -> String {
        guard let colon = address.lastIndex(of: ":") else { return "" }
        return String(address[address.index(after: colon)...])
    }
}

public struct NetworkProcessSnapshot {
    public let entries: [NetworkProcessEntry]
    public let warnings: String
    public let date: Date
}

public struct BundleInspection {
    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String
    public let build: String
    public let executable: String
    public let architectures: [String]
    public let infoXML: String
    public let entitlementsXML: String
    public let signatureReport: String
    public let signatureValid: Bool
    public let signatureSummary: String
    public var summary: String {
        "名称：\(name)\n路径：\(url.path)\nBundle ID：\(bundleID)\n版本：\(version) (\(build))\n可执行文件：\(executable)\n架构：\(architectures.joined(separator: ", "))\n\n\(signatureReport)"
    }
}

public enum SystemInspectionTools {
    /// lsof field mode is parsed by field identifiers, never by column spacing or command names.
    public static func parseLSOF(_ text: String) -> [NetworkProcessEntry] {
        var entries: [NetworkProcessEntry] = []
        var pid = 0, command = "", user = ""
        var descriptor = "", family = "", proto = "", address = "", state = ""
        func flush() {
            guard pid > 0, !descriptor.isEmpty, ["TCP", "UDP"].contains(proto), !address.isEmpty else { return }
            let parts = address.components(separatedBy: "->")
            entries.append(NetworkProcessEntry(pid: pid, command: command, user: user, descriptor: descriptor, family: family, protocolName: proto, localAddress: parts[0], remoteAddress: parts.count > 1 ? parts[1] : "", state: state))
        }
        for field in text.components(separatedBy: CharacterSet(charactersIn: "\n\0")) where !field.isEmpty {
            let value = String(field.dropFirst())
            switch field.first {
            case "p": flush(); pid = Int(value) ?? 0; command = ""; user = ""; descriptor = ""; family = ""; proto = ""; address = ""; state = ""
            case "c": command = value
            case "u": user = value
            case "L": user = value
            case "f": flush(); descriptor = value; family = ""; proto = ""; address = ""; state = ""
            case "t": family = value
            case "P": proto = value.uppercased()
            case "n": address = value
            case "T": if value.hasPrefix("ST=") { state = String(value.dropFirst(3)) }
            default: break
            }
        }
        flush()
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }.sorted {
            let left = Int($0.localPort) ?? 0, right = Int($1.localPort) ?? 0
            return left == right ? ($0.pid == $1.pid ? $0.id < $1.id : $0.pid < $1.pid) : left < right
        }
    }

    public static func networkSnapshot() throws -> NetworkProcessSnapshot {
        let result = try ReadOnlyProcess.run("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-iUDP", "-F0pcuLftPnT"], timeout: 15)
        let output = String(decoding: result.stdout, as: UTF8.self)
        let warning = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0 || result.status == 1 else { throw ToolError.invalid("lsof 查询失败 (\(result.status))：\(warning)") }
        let limitNote = result.truncated ? "结果超过 16 MB，部分条目已截断。" : ""
        return NetworkProcessSnapshot(entries: parseLSOF(output), warnings: [warning, limitNote].filter { !$0.isEmpty }.joined(separator: "\n"), date: Date())
    }

    public static func networkTSV(_ entries: [NetworkProcessEntry]) -> String {
        (["协议\t本机地址\t远端地址\t状态\tPID\t进程\t用户\tFD"] + entries.map {
            [$0.protocolName, $0.localAddress, $0.remoteAddress, $0.state, String($0.pid), $0.command, $0.user, $0.descriptor].map { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t")
        }).joined(separator: "\n")
    }

    public static func inspectBundle(_ url: URL) throws -> BundleInspection {
        guard url.pathExtension.lowercased() == "app" else { throw ToolError.invalid("请选择 macOS .app 应用包") }
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let infoURL = contents.appendingPathComponent("Info.plist")
        let size = try infoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8 * 1024 * 1024 else { throw ToolError.invalid("Info.plist 超过 8 MB") }
        let document = try PropertyListTools.parse(Data(contentsOf: infoURL))
        guard let info = document.object as? [String: Any] else { throw ToolError.invalid("应用 Info.plist 的根节点必须为字典") }
        let executable = info["CFBundleExecutable"] as? String ?? ""
        var architectures: [String] = []
        // CFBundleExecutable is a file name, not a path supplied to execute or traverse.
        if !executable.isEmpty && !executable.contains("/") && executable != "." && executable != ".." {
            architectures = (try? executableArchitectures(contents.appendingPathComponent("MacOS").appendingPathComponent(executable))) ?? []
        }
        var staticCode: SecStaticCode?
        let creation = SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &staticCode)
        var report = "", summary = "无法读取签名", valid = false, entitlements = ""
        if creation == errSecSuccess, let staticCode {
            var signing: CFDictionary?
            let copyStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signing)
            let validation = SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil)
            valid = validation == errSecSuccess
            let values = signing as? [String: Any] ?? [:]
            let flags = (values[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            let adhoc = flags & 0x2 != 0
            let identifier = values[kSecCodeInfoIdentifier as String] as? String
            let certificates = values[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
            let signed = identifier != nil
            let type = signed ? (adhoc ? "Ad-hoc 本地签名" : "证书签名") : "未签名"
            summary = signed ? "\(type) · \(valid ? "有效" : "验证失败")" : "未签名"
            var lines = ["签名类型：\(type)", "静态签名校验（所有架构）：\(valid ? "通过" : statusText(validation))"]
            if copyStatus != errSecSuccess { lines.append("签名信息：\(statusText(copyStatus))") }
            if let identifier { lines.append("签名标识：\(identifier)") }
            if let team = values[kSecCodeInfoTeamIdentifier as String] as? String { lines.append("Team ID：\(team)") }
            if let hash = values[kSecCodeInfoUnique as String] as? Data { lines.append("CDHash：\(hash.hexString)") }
            if let time = values[kSecCodeInfoTimestamp as String] as? Date { lines.append("安全时间戳：\(ISO8601DateFormatter().string(from: time))") }
            lines.append("签名 flags：0x\(String(flags, radix: 16))")
            for (index, certificate) in certificates.enumerated() {
                let subject = SecCertificateCopySubjectSummary(certificate) as String? ?? "未命名证书"
                lines.append("证书 \(index + 1)：\(subject)")
            }
            if let value = values[kSecCodeInfoEntitlementsDict as String] { entitlements = (try? PropertyListTools.xml(value)) ?? "无法序列化 entitlements" }
            lines.append("\n此处仅检查本地静态代码签名；签名有效不代表通过 Gatekeeper 或已获 Apple 公证。")
            report = lines.joined(separator: "\n")
        } else { report = "签名读取失败：\(statusText(creation))" }
        return BundleInspection(url: url, name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? url.deletingPathExtension().lastPathComponent, bundleID: info["CFBundleIdentifier"] as? String ?? "—", version: info["CFBundleShortVersionString"] as? String ?? "—", build: info["CFBundleVersion"] as? String ?? "—", executable: executable.isEmpty ? "—" : executable, architectures: architectures.isEmpty ? ["非 Mach-O 或无法读取"] : architectures, infoXML: try PropertyListTools.xml(info), entitlementsXML: entitlements, signatureReport: report, signatureValid: valid, signatureSummary: summary)
    }

    public static func executableArchitectures(_ url: URL) throws -> [String] {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        return try machOArchitectures(handle.read(upToCount: 8192) ?? Data())
    }

    public static func machOArchitectures(_ data: Data) throws -> [String] {
        func word(_ index: Int, little: Bool) throws -> UInt32 {
            guard index >= 0, index + 4 <= data.count else { throw ToolError.invalid("Mach-O 头被截断") }
            let bytes = Array(data[index..<(index + 4)])
            return little ? UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24 : UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        }
        func name(_ cpu: UInt32) -> String {
            switch cpu { case 7: return "i386"; case 0x01000007: return "x86_64"; case 12: return "arm"; case 0x0100000c: return "arm64"; case 0x0200000c: return "arm64_32"; case 18: return "ppc"; case 0x01000012: return "ppc64"; default: return "CPU 0x\(String(cpu, radix: 16))" }
        }
        let magic = try word(0, little: false)
        switch magic {
        case 0xfeedface, 0xfeedfacf: return [name(try word(4, little: false))]
        case 0xcefaedfe, 0xcffaedfe: return [name(try word(4, little: true))]
        case 0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca:
            let little = magic == 0xbebafeca || magic == 0xbfbafeca
            let count = Int(try word(4, little: little)), stride = (magic == 0xcafebabf || magic == 0xbfbafeca) ? 32 : 20
            guard (1...128).contains(count), data.count >= 8 + count * stride else { throw ToolError.invalid("无效的 Universal Mach-O 头") }
            return try (0..<count).map { name(try word(8 + $0 * stride, little: little)) }
        default: throw ToolError.invalid("文件不是 Mach-O 可执行文件")
        }
    }

    private static func statusText(_ status: OSStatus) -> String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
        return "\(message) (\(status))"
    }
}

/// Both pipes are drained concurrently. Output storage is bounded while the remaining bytes
/// continue to drain, avoiding a child blocked on stderr and a parent blocked on stdout.
private enum ReadOnlyProcess {
    struct Result { let stdout: Data; let stderr: Data; let status: Int32; let truncated: Bool }
    private final class Capture {
        let lock = NSLock()
        var bytes = Data()
        var truncated = false
        func drain(_ handle: FileHandle, limit: Int) {
            defer { try? handle.close() }
            while let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty {
                lock.lock(); let available = max(0, limit - bytes.count)
                bytes.append(chunk.prefix(available)); truncated = truncated || chunk.count > available; lock.unlock()
            }
        }
    }
    static func run(_ executable: String, arguments: [String], timeout: TimeInterval) throws -> Result {
        let process = Process(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        process.standardInput = FileHandle.nullDevice; process.standardOutput = stdout; process.standardError = stderr
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        let out = Capture(), err = Capture(), group = DispatchGroup()
        try process.run()
        group.enter(); DispatchQueue.global(qos: .userInitiated).async { out.drain(stdout.fileHandleForReading, limit: 16 * 1024 * 1024); group.leave() }
        group.enter(); DispatchQueue.global(qos: .userInitiated).async { err.drain(stderr.fileHandleForReading, limit: 128 * 1024); group.leave() }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        process.waitUntilExit(); deadline.cancel(); group.wait()
        return Result(stdout: out.bytes, stderr: err.bytes, status: process.terminationStatus, truncated: out.truncated || err.truncated)
    }
}
