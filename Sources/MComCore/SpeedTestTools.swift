import Foundation

public enum SpeedTestRegion: String, CaseIterable, Identifiable, Sendable {
    case automatic = "自动选择", domestic = "国内", international = "国际", custom = "自定义"
    public var id: String { rawValue }
}

public enum SpeedTestEndpointKind: String, CaseIterable, Identifiable, Sendable {
    case bytes = "bytes 参数", libreSpeed = "LibreSpeed"
    public var id: String { rawValue }
}

public struct SpeedTestNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let domestic: Bool
    public let custom: Bool
    public let kind: SpeedTestEndpointKind
    public let downloadURL: URL
    public let uploadURL: URL?
    public let latencyURL: URL

    public init(id: String = UUID().uuidString, name: String, domestic: Bool = false, custom: Bool = true, kind: SpeedTestEndpointKind = .bytes, downloadURL: URL, uploadURL: URL? = nil, latencyURL: URL? = nil) throws {
        try SpeedTestTools.validateEndpoint(downloadURL)
        if let uploadURL { try SpeedTestTools.validateEndpoint(uploadURL) }
        if let latencyURL { try SpeedTestTools.validateEndpoint(latencyURL) }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError.invalid("请填写节点名称") }
        guard kind != .libreSpeed || latencyURL != nil || uploadURL != nil else { throw ToolError.invalid("LibreSpeed 节点需要提供 empty.php 延迟接口或上传接口") }
        self.id = id; self.name = name; self.domestic = domestic; self.custom = custom; self.kind = kind
        self.downloadURL = downloadURL; self.uploadURL = uploadURL
        self.latencyURL = latencyURL ?? (kind == .libreSpeed ? uploadURL! : downloadURL)
    }

    public func downloadRequestURL(bytes: Int) throws -> URL {
        guard bytes > 0, bytes <= 64 * 1_024 * 1_024 else { throw ToolError.invalid("下载请求大小必须在 1 B 与 64 MiB 之间") }
        if kind == .libreSpeed, bytes % (1_024 * 1_024) != 0 { throw ToolError.invalid("LibreSpeed 下载块必须是 1 MiB 的整数倍") }
        return try SpeedTestTools.queryURL(downloadURL, replacing: kind == .bytes ? "bytes" : "ckSize", value: String(kind == .bytes ? bytes : bytes / (1_024 * 1_024)))
    }

    public func latencyRequestURL() throws -> URL {
        if kind == .bytes { return try SpeedTestTools.queryURL(latencyURL, replacing: "bytes", value: "0") }
        return try SpeedTestTools.queryURL(latencyURL, replacing: nil, value: nil)
    }
}

public enum SpeedTestTools {
    /// Sources: Cloudflare's official speedtest README and the LibreSpeed CLI's
    /// public https://librespeed.org/backend-servers/servers.php list (2026-10).
    /// Availability is always probed again; there are no assumed mainland-China nodes.
    public static var publicNodes: [SpeedTestNode] {
        let definitions: [(String, String, String, String?, SpeedTestEndpointKind)] = [
            ("cloudflare", "Cloudflare · 全球 Anycast", "https://speed.cloudflare.com/__down", "https://speed.cloudflare.com/__up", .bytes),
            ("librespeed-tokyo", "东京 · A573 / LibreSpeed", "https://librespeed.a573.net/backend/garbage.php", "https://librespeed.a573.net/backend/empty.php", .libreSpeed),
            ("librespeed-la", "洛杉矶 · Clouvider / LibreSpeed", "https://la.speedtest.clouvider.net/backend/garbage.php", "https://la.speedtest.clouvider.net/backend/empty.php", .libreSpeed),
            ("librespeed-amsterdam", "阿姆斯特丹 · Clouvider / LibreSpeed", "https://ams.speedtest.clouvider.net/backend/garbage.php", "https://ams.speedtest.clouvider.net/backend/empty.php", .libreSpeed)
        ]
        return definitions.compactMap { id, name, down, up, kind in
            guard let download = URL(string: down) else { return nil }
            let upload = up.flatMap(URL.init(string:))
            return try? SpeedTestNode(id: id, name: name, custom: false, kind: kind, downloadURL: download, uploadURL: upload)
        }
    }

    public static func candidates(region: SpeedTestRegion, customNodes: [SpeedTestNode]) -> [SpeedTestNode] {
        switch region {
        case .automatic: return Array((customNodes + publicNodes).prefix(12))
        case .domestic: return Array(customNodes.filter(\.domestic).prefix(12))
        case .international: return Array((publicNodes + customNodes.filter { !$0.domestic }).prefix(12))
        case .custom: return Array(customNodes.prefix(12))
        }
    }

    public static func validateEndpoint(_ url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else {
            throw ToolError.invalid("测速接口需为有效的 HTTP / HTTPS URL，不支持内嵌账号或 URL 片段")
        }
    }

    public static func queryURL(_ url: URL, replacing name: String?, value: String?) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw ToolError.invalid("无法解析测速接口 URL") }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == name || $0.name == "mcomNonce" }
        if let name, let value { items.append(URLQueryItem(name: name, value: value)) }
        items.append(URLQueryItem(name: "mcomNonce", value: UUID().uuidString))
        components.queryItems = items
        guard let output = components.url else { throw ToolError.invalid("无法构造测速请求 URL") }
        return output
    }

    public static func megabitsPerSecond(bytes: Int64, seconds: Double) -> Double? {
        guard bytes > 0, seconds.isFinite, seconds > 0 else { return nil }
        return Double(bytes) * 8 / seconds / 1_000_000
    }

    public static func median(_ samples: [Double]) -> Double? {
        let values = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !values.isEmpty else { return nil }
        let middle = values.count / 2
        return values.count % 2 == 0 ? (values[middle - 1] + values[middle]) / 2 : values[middle]
    }

    public static func jitter(_ samples: [Double]) -> Double? {
        guard samples.count > 1, samples.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        return zip(samples.dropFirst(), samples).map { abs($0.0 - $0.1) }.reduce(0, +) / Double(samples.count - 1)
    }
}
