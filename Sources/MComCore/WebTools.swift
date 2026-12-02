import Foundation

public enum WebTools {
    public static let statuses: [Int: (String, String)] = [
        100:("Continue", "继续发送请求体"),101:("Switching Protocols", "切换协议"),102:("Processing", "处理中"),103:("Early Hints", "预加载提示"),
        200:("OK", "请求成功"),201:("Created", "资源已创建"),202:("Accepted", "已接受，尚未处理完成"),203:("Non-Authoritative Information", "非权威信息"),204:("No Content", "成功，无响应体"),205:("Reset Content", "重置内容"),206:("Partial Content", "范围请求成功"),207:("Multi-Status", "多状态响应"),208:("Already Reported", "已报告"),226:("IM Used", "增量响应"),
        300:("Multiple Choices", "多种选择"),301:("Moved Permanently", "永久重定向"),302:("Found", "临时重定向"),303:("See Other", "使用 GET 获取另一资源"),304:("Not Modified", "缓存仍有效"),307:("Temporary Redirect", "临时重定向，保持方法"),308:("Permanent Redirect", "永久重定向，保持方法"),
        400:("Bad Request", "请求格式错误"),401:("Unauthorized", "需要身份认证"),402:("Payment Required", "保留：需要付款"),403:("Forbidden", "无访问权限"),404:("Not Found", "资源不存在"),405:("Method Not Allowed", "不支持此请求方法"),406:("Not Acceptable", "无可接受的响应格式"),407:("Proxy Authentication Required", "代理需要认证"),408:("Request Timeout", "请求超时"),409:("Conflict", "资源状态冲突"),410:("Gone", "资源永久删除"),411:("Length Required", "需要 Content-Length"),412:("Precondition Failed", "前置条件失败"),413:("Content Too Large", "请求体过大"),414:("URI Too Long", "URI 过长"),415:("Unsupported Media Type", "不支持此媒体类型"),416:("Range Not Satisfiable", "无法满足范围请求"),417:("Expectation Failed", "无法满足 Expect"),418:("I'm a teapot", "历史趣味状态码，未使用"),421:("Misdirected Request", "请求发送到错误服务端"),422:("Unprocessable Content", "语法正确，语义无法处理"),423:("Locked", "资源锁定"),424:("Failed Dependency", "依赖操作失败"),425:("Too Early", "拒绝可能被重放的请求"),426:("Upgrade Required", "需要升级协议"),428:("Precondition Required", "需要条件请求"),429:("Too Many Requests", "请求频率过高"),431:("Request Header Fields Too Large", "请求头过大"),451:("Unavailable For Legal Reasons", "因法律原因不可用"),
        500:("Internal Server Error", "服务端内部错误"),501:("Not Implemented", "功能未实现"),502:("Bad Gateway", "上游响应无效"),503:("Service Unavailable", "服务暂时不可用"),504:("Gateway Timeout", "上游响应超时"),505:("HTTP Version Not Supported", "不支持 HTTP 版本"),506:("Variant Also Negotiates", "内容协商配置错误"),507:("Insufficient Storage", "存储空间不足"),508:("Loop Detected", "检测到循环"),510:("Not Extended", "历史扩展状态码"),511:("Network Authentication Required", "需要网络认证")
    ]
    public static let commonStatusCodes = [200, 201, 202, 204, 206, 301, 302, 304, 307, 308, 400, 401, 403, 404, 405, 408, 409, 413, 415, 422, 429, 500, 501, 502, 503, 504]
    public static func status(_ query: String, includeAll: Bool = false) -> String {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = filter.isEmpty && !includeAll ? commonStatusCodes : statuses.keys.sorted()
        let found = candidates.filter { filter.isEmpty || String($0).contains(filter) || statuses[$0]!.0.localizedCaseInsensitiveContains(filter) || statuses[$0]!.1.contains(filter) }
        return found.isEmpty ? "未找到状态码" : found.map { "\($0)  \(statuses[$0]!.0)\n     \(statuses[$0]!.1)" }.joined(separator: "\n\n")
    }
    public static func urlInfo(_ text: String) throws -> String {
        guard let components = URLComponents(string: text), let scheme = components.scheme, ["http", "https", "ws", "wss", "ftp"].contains(scheme.lowercased()), components.host != nil else { throw ToolError.invalid("请输入包含协议与主机的 URL") }
        return "协议       \(scheme)\n主机       \(components.host ?? "")\n端口       \(components.port.map(String.init) ?? "默认")\n路径       \(components.path)\n片段       \(components.fragment ?? "")\n用户名     \(components.user ?? "")\n\n查询参数\n" + (components.queryItems ?? []).map { "\($0.name) = \($0.value ?? "⟨无值⟩")" }.joined(separator: "\n")
    }
    public static func jwt(_ text: String) throws -> String {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw ToolError.invalid("JWT 应为 header.payload.signature 三段") }
        func decode(_ part: Substring) throws -> String {
            var base = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"); base += String(repeating: "=", count: (4 - base.count % 4) % 4)
            guard let data = Data(base64Encoded: base) else { throw ToolError.invalid("JWT Base64URL 格式错误") }; return try FormatTools.jsonString(JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
        }
        return "Header\n\(try decode(parts[0]))\n\nPayload\n\(try decode(parts[1]))\n\n签名尚未验证；此工具仅解码内容。"
    }
    public static func escapeHTML(_ text: String) -> String { text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;") }
    public static func unescapeHTML(_ text: String) -> String {
        var result = text
        let regex = try! NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);")
        for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let range = Range(match.range(at: 1), in: result), let full = Range(match.range, in: result) else { continue }; let raw = String(result[range])
            if let code = UInt32(raw.hasPrefix("x") ? String(raw.dropFirst()) : raw, radix: raw.hasPrefix("x") ? 16 : 10), let scalar = UnicodeScalar(code) { result.replaceSubrange(full, with: String(scalar)) }
        }
        for (from, to) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", "\u{00a0}"), ("&amp;", "&")] { result = result.replacingOccurrences(of: from, with: to) }; return result
    }
    public static func jsonPointer(_ text: String, pointer: String) throws -> String {
        var object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
        if pointer.isEmpty { return try FormatTools.jsonString(object) }
        guard pointer.hasPrefix("/") else { throw ToolError.invalid("JSON Pointer 以 / 开头，例如 /users/0/name") }
        for raw in pointer.dropFirst().components(separatedBy: "/") {
            let key = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let dict = object as? [String: Any], let value = dict[key] { object = value }
            else if let array = object as? [Any], let index = Int(key), index >= 0, index < array.count { object = array[index] }
            else { throw ToolError.invalid("路径不存在：\(key)") }
        }; return try FormatTools.jsonString(object)
    }
}
