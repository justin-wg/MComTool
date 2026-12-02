import Foundation
import CoreFoundation

public struct PropertyListDocument {
    public let object: Any
    public let format: PropertyListSerialization.PropertyListFormat
    public var formatName: String {
        switch format { case .binary: return "Binary plist"; case .xml: return "XML plist"; case .openStep: return "OpenStep plist"; @unknown default: return "plist" }
    }
    public var rootDescription: String {
        if let value = object as? [String: Any] { return "Dictionary · \(value.count) 个键" }
        if let value = object as? [Any] { return "Array · \(value.count) 项" }
        if object is Data { return "Data" }; if object is Date { return "Date" }; if object is NSNumber { return "Number / Boolean" }; return "String"
    }
}

public enum PropertyListTools {
    /// JSON uses explicit tags for types JSON cannot represent. Dictionary tags are escaped,
    /// so arbitrary plist keys remain lossless during a plist → JSON → plist round trip.
    public static let jsonTypeNote = "Data 使用 {\"$plist\":\"data\",\"base64\":\"…\"}；Date 使用 date 标签、iso8601 及 secondsSince1970，保留秒的小数精度。包含 $plist 键的普通字典加 dictionary 包装以避免冲突。JSON null 不能转换为 plist。"

    public static func parse(_ data: Data) throws -> PropertyListDocument {
        guard !data.isEmpty else { throw ToolError.invalid("plist 内容为空") }
        var format = PropertyListSerialization.PropertyListFormat.xml
        do {
            let value = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
            return PropertyListDocument(object: value, format: format)
        } catch { throw ToolError.invalid("无效的 plist：\(error.localizedDescription)") }
    }

    public static func serialize(_ object: Any, format: PropertyListSerialization.PropertyListFormat) throws -> Data {
        guard PropertyListSerialization.propertyList(object, isValidFor: format) else { throw ToolError.invalid("数据包含 plist 不支持的类型") }
        return try PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0)
    }

    public static func xml(_ object: Any) throws -> String { String(decoding: try serialize(object, format: .xml), as: UTF8.self) }

    public static func json(_ object: Any) throws -> String {
        let value = try encodeJSON(object, depth: 0)
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func parseJSON(_ input: String) throws -> Any {
        do {
            let value = try JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed])
            let object = try decodeJSON(value, depth: 0)
            guard PropertyListSerialization.propertyList(object, isValidFor: .binary) else { throw ToolError.invalid("JSON 包含 plist 不支持的类型") }
            return object
        } catch let error as ToolError { throw error }
        catch { throw ToolError.invalid("无效的 JSON：\(error.localizedDescription)") }
    }

    private static func encodeJSON(_ object: Any, depth: Int) throws -> Any {
        guard depth < 256 else { throw ToolError.invalid("嵌套层级超过 256") }
        if let value = object as? Data { return ["$plist": "data", "base64": value.base64EncodedString()] }
        if let value = object as? Date { return ["$plist": "date", "iso8601": dateFormatter.string(from: value), "secondsSince1970": value.timeIntervalSince1970] }
        if let values = object as? [String: Any] {
            let result = try values.mapValues { try encodeJSON($0, depth: depth + 1) }
            return values["$plist"] != nil ? ["$plist": "dictionary", "values": result] : result
        }
        if let values = object as? [Any] { return try values.map { try encodeJSON($0, depth: depth + 1) } }
        if let value = object as? NSNumber {
            guard value.doubleValue.isFinite else { throw ToolError.invalid("JSON 无法表示 NaN 或无限大") }
            return value
        }
        if let value = object as? String { return value }
        throw ToolError.invalid("无法转换 plist 类型为 JSON")
    }

    private static func decodeJSON(_ object: Any, depth: Int) throws -> Any {
        guard depth < 256 else { throw ToolError.invalid("嵌套层级超过 256") }
        if object is NSNull { throw ToolError.invalid("plist 不支持 JSON null") }
        if let values = object as? [String: Any] {
            if let tag = values["$plist"] as? String {
                switch tag {
                case "data":
                    guard values.count == 2, let text = values["base64"] as? String, let data = Data(base64Encoded: text) else { throw ToolError.invalid("无效的 plist Data 标签，需要合法 base64") }; return data
                case "date":
                    guard (2...3).contains(values.count), let text = values["iso8601"] as? String, let date = dateFormatter.date(from: text) ?? basicDateFormatter.date(from: text) else { throw ToolError.invalid("无效的 plist Date 标签，需要 ISO 8601 日期") }
                    if let seconds = values["secondsSince1970"] {
                        guard let number = seconds as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { throw ToolError.invalid("无效的 Date secondsSince1970") }
                        return Date(timeIntervalSince1970: number.doubleValue)
                    }
                    guard values.count == 2 else { throw ToolError.invalid("Date 标签包含未知字段") }
                    return date
                case "dictionary":
                    guard values.count == 2, let children = values["values"] as? [String: Any] else { throw ToolError.invalid("无效的 plist Dictionary 标签") }
                    return try children.mapValues { try decodeJSON($0, depth: depth + 1) }
                default: break
                }
            }
            return try values.mapValues { try decodeJSON($0, depth: depth + 1) }
        }
        if let values = object as? [Any] { return try values.map { try decodeJSON($0, depth: depth + 1) } }
        return object
    }

    private static var dateFormatter: ISO8601DateFormatter { let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter }
    private static var basicDateFormatter: ISO8601DateFormatter { let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime]; return formatter }
}
