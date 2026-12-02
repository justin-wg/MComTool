import Foundation
import CoreFoundation

public enum DocumentFormat: String, CaseIterable, Identifiable { case json = "JSON", xml = "XML", toml = "TOML"; public var id: String { rawValue } }
public enum FormatTools {
    public static func convert(_ input: String, from: DocumentFormat, to: DocumentFormat, compact: Bool = false) throws -> String {
        guard input.utf8.count <= 4 * 1024 * 1024 else { throw ToolError.invalid("格式转换输入上限为 4 MB") }
        if from == .xml && to == .xml { return try xmlDocument(input).xmlString(options: compact ? [] : [.nodePrettyPrint]) }
        let object: Any
        switch from {
        case .json: object = try JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed])
        case .toml: object = try SimpleTOML.parse(input)
        case .xml:
            let document = try xmlDocument(input); guard let root = document.rootElement() else { throw ToolError.invalid("XML 缺少根元素") }
            object = [root.name ?? "root": try xmlValue(root)]
        }
        switch to {
        case .json: return try jsonString(object, compact: compact)
        case .toml:
            guard let dictionary = object as? [String: Any] else { throw ToolError.invalid("TOML 顶层必须是对象") }; return try SimpleTOML.serialize(dictionary)
        case .xml:
            let root: XMLElement
            if let dict = object as? [String: Any], dict.count == 1, let entry = dict.first { root = try xmlElement(entry.key, value: entry.value) }
            else { root = try xmlElement("root", value: object) }
            let document = XMLDocument(rootElement: root); document.version = "1.0"; document.characterEncoding = "UTF-8"
            return document.xmlString(options: compact ? [] : [.nodePrettyPrint])
        }
    }
    public static func jsonString(_ object: Any, compact: Bool = false) throws -> String {
        let options: JSONSerialization.WritingOptions = compact ? [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes] : [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: options), as: UTF8.self)
    }
    private static func xmlDocument(_ text: String) throws -> XMLDocument {
        guard text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil, text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw ToolError.invalid("XML 工具不接受 DTD 和外部实体") }
        return try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever])
    }
    private static func xmlValue(_ element: XMLElement, depth: Int = 0) throws -> Any {
        guard depth < 128 else { throw ToolError.invalid("XML 嵌套过深") }
        let children = (element.children ?? []).compactMap { $0 as? XMLElement }
        let text = (element.children ?? []).filter { $0.kind == .text }.compactMap(\.stringValue).joined()
        if !children.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw ToolError.invalid("XML 混合内容无法无损映射到 JSON，请保留 XML 格式") }
        var dictionary: [String: Any] = [:]
        if let attributes = element.attributes, !attributes.isEmpty { dictionary["@attributes"] = Dictionary(uniqueKeysWithValues: attributes.map { ($0.name ?? "", $0.stringValue ?? "") }) }
        if children.isEmpty { if dictionary.isEmpty { return element.stringValue ?? "" }; dictionary["#text"] = element.stringValue ?? ""; return dictionary }
        for child in children {
            let key = child.name ?? "item", value = try xmlValue(child, depth: depth + 1)
            if let existing = dictionary[key] { if var array = existing as? [Any] { array.append(value); dictionary[key] = array } else { dictionary[key] = [existing, value] } }
            else { dictionary[key] = value }
        }
        return dictionary
    }
    private static func xmlElement(_ name: String, value: Any, depth: Int = 0) throws -> XMLElement {
        guard depth < 128 else { throw ToolError.invalid("数据嵌套过深") }
        guard name.range(of: "^[A-Za-z_][A-Za-z0-9_.-]*$", options: .regularExpression) != nil else { throw ToolError.invalid("JSON 键 \(name) 不是支持的 XML 元素名（支持英文字母、数字、_、.、-）") }
        guard !(value is NSNull) else { throw ToolError.invalid("XML 没有通用的 null 表示，无法无损转换") }
        let element = XMLElement(name: name)
        if let dictionary = value as? [String: Any] {
            if let attributes = dictionary["@attributes"] as? [String: Any] {
                for key in attributes.keys.sorted() {
                    guard key.range(of: "^[A-Za-z_][A-Za-z0-9_.-]*$", options: .regularExpression) != nil else { throw ToolError.invalid("XML 属性名无效：\(key)") }
                    element.addAttribute(XMLNode.attribute(withName: key, stringValue: try scalar(attributes[key]!)) as! XMLNode)
                }
            } else if dictionary["@attributes"] != nil { throw ToolError.invalid("@attributes 必须是对象") }
            let childKeys = dictionary.keys.filter { $0 != "@attributes" && $0 != "#text" }.sorted()
            if dictionary["#text"] != nil && !childKeys.isEmpty { throw ToolError.invalid("#text 与子元素不能混用，无法保证文本顺序") }
            if let text = dictionary["#text"] { element.stringValue = try scalar(text) }
            for key in childKeys {
                if let array = dictionary[key] as? [Any] { for item in array { element.addChild(try xmlElement(key, value: item, depth: depth + 1)) } }
                else { element.addChild(try xmlElement(key, value: dictionary[key]!, depth: depth + 1)) }
            }
        } else if let array = value as? [Any] { for item in array { element.addChild(try xmlElement("item", value: item, depth: depth + 1)) } }
        else { element.stringValue = try scalar(value) }
        return element
    }
    private static func scalar(_ value: Any) throws -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue }
        throw ToolError.invalid("XML 文本和属性值必须是字符串、数字或布尔值")
    }
}

/// A deliberately bounded TOML subset. Unsupported constructs fail explicitly rather than changing data silently.
/// Supports tables, dotted keys, scalar values, arrays, inline tables, quoted keys and comments.
public enum SimpleTOML {
    public static func parse(_ input: String) throws -> [String: Any] {
        var output: [String: Any] = [:], section: [String] = []; var declared = Set<String>()
        var logical = "", depth = 0
        let lines = input.components(separatedBy: .newlines)
        for (index, raw) in lines.enumerated() {
            let line = stripComment(raw).trimmingCharacters(in: .whitespaces)
            guard !line.contains("\"\"\"") && !line.contains("'''") else { throw ToolError.invalid("TOML 第 \(index + 1) 行：当前支持单行字符串，不支持多行字符串") }
            if line.isEmpty { continue }
            if logical.isEmpty && line.hasPrefix("[") {
                guard !line.hasPrefix("[["), line.hasSuffix("]") else { throw ToolError.invalid("TOML 第 \(index + 1) 行：表头不完整或使用了暂不支持的数组表 [[table]]") }
                section = try keys(String(line.dropFirst().dropLast())); let identifier = section.joined(separator: "\0")
                guard declared.insert(identifier).inserted else { throw ToolError.invalid("TOML 重复定义表：\(section.joined(separator: "."))") }
                try ensureTable(&output, path: section); continue
            }
            logical += (logical.isEmpty ? "" : "\n") + line
            depth += brackets(line)
            if depth > 0 { continue }; guard depth == 0 else { throw ToolError.invalid("TOML 括号不匹配") }
            guard let equal = splitPosition(logical, character: "=") else { throw ToolError.invalid("TOML 第 \(index + 1) 行：缺少 =") }
            let key = try keys(String(logical[..<equal])); let value = try parseValue(String(logical[logical.index(after: equal)...]), depth: 0)
            try insert(&output, path: section + key, value: value); logical = ""
        }
        guard logical.isEmpty else { throw ToolError.invalid("TOML 数组或内联表未闭合") }; return output
    }
    public static func serialize(_ dictionary: [String: Any]) throws -> String {
        var sections: [String] = []
        func table(_ dict: [String: Any], path: [String], depth: Int) throws {
            guard depth < 128 else { throw ToolError.invalid("TOML 嵌套过深") }
            var lines: [String] = []; if !path.isEmpty { lines.append("[\(path.map(quoteKey).joined(separator: "."))]") }
            for key in dict.keys.sorted() where !(dict[key] is [String: Any]) { lines.append("\(quoteKey(key)) = \(try valueString(dict[key]!))") }
            if !lines.isEmpty { sections.append(lines.joined(separator: "\n")) }
            for key in dict.keys.sorted() { if let child = dict[key] as? [String: Any] { try table(child, path: path + [key], depth: depth + 1) } }
        }
        try table(dictionary, path: [], depth: 0); return sections.joined(separator: "\n\n")
    }
    private static func valueString(_ value: Any, depth: Int = 0) throws -> String {
        guard depth < 128 else { throw ToolError.invalid("TOML 嵌套过深") }
        if let text = value as? String { return try FormatTools.jsonString(text, compact: true) }
        if value is NSNull { throw ToolError.invalid("TOML 不支持 null，请先删除或替换空值") }
        if let number = value as? NSNumber { if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }; guard number.doubleValue.isFinite else { throw ToolError.invalid("无法转换非有限数字") }; return number.stringValue }
        if let array = value as? [Any] { return "[\(try array.map { try valueString($0, depth: depth + 1) }.joined(separator: ", "))]" }
        if let dictionary = value as? [String: Any] { return "{ \(try dictionary.keys.sorted().map { "\(quoteKey($0)) = \(try valueString(dictionary[$0]!, depth: depth + 1))" }.joined(separator: ", ")) }" }
        throw ToolError.invalid("不支持的 TOML 值")
    }
    private static func parseValue(_ raw: String, depth: Int) throws -> Any {
        guard depth < 128 else { throw ToolError.invalid("TOML 嵌套过深") }; let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolError.invalid("TOML 值不能为空") }
        if text.hasPrefix("\"") {
            let data = Data(text.utf8); guard let value = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String else { throw ToolError.invalid("TOML 字符串错误") }; return value
        }
        if text.hasPrefix("'") { guard text.count >= 2, text.hasSuffix("'"), !text.dropFirst().dropLast().contains("'") else { throw ToolError.invalid("TOML 字面量字符串错误") }; return String(text.dropFirst().dropLast()) }
        if text == "true" { return true }; if text == "false" { return false }
        if text.hasPrefix("[") {
            guard text.hasSuffix("]") else { throw ToolError.invalid("TOML 数组未闭合") }; let parts = try splitTop(String(text.dropFirst().dropLast()), character: ",")
            return try parts.enumerated().compactMap { index, part -> Any? in if part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { guard parts.count == 1 || index == parts.count - 1 else { throw ToolError.invalid("TOML 数组包含空元素") }; return nil }; return try parseValue(part, depth: depth + 1) }
        }
        if text.hasPrefix("{") {
            guard text.hasSuffix("}") else { throw ToolError.invalid("TOML 内联表未闭合") }; var dict: [String: Any] = [:]
            let inner = String(text.dropFirst().dropLast()); if inner.trimmingCharacters(in: .whitespaces).isEmpty { return dict }
            for part in try splitTop(inner, character: ",") {
                guard let equal = splitPosition(part, character: "=") else { throw ToolError.invalid("TOML 内联表需要 key = value") }
                try insert(&dict, path: keys(String(part[..<equal])), value: parseValue(String(part[part.index(after: equal)...]), depth: depth + 1))
            }; return dict
        }
        // Dates become strings on conversion; the UI discloses this mapping.
        if text.range(of: "^\\d{4}-\\d{2}-\\d{2}([Tt ]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})?)?$|^\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?$", options: .regularExpression) != nil { return text }
        guard text.range(of: "^[+-]?(0|[1-9][0-9]*)(_[0-9]+)*$", options: .regularExpression) != nil || text.range(of: "^0[xob][0-9A-Fa-f]+(_[0-9A-Fa-f]+)*$", options: .regularExpression) != nil || text.range(of: "^[+-]?(0|[1-9][0-9]*)(_[0-9]+)*(\\.[0-9]+(_[0-9]+)*)?([eE][+-]?[0-9]+(_[0-9]+)*)?$", options: .regularExpression) != nil else { throw ToolError.invalid("无法解析 TOML 值：\(text.prefix(80))（不支持 nan / inf）") }
        let clean = text.replacingOccurrences(of: "_", with: "")
        if clean.hasPrefix("0x"), let number = Int64(clean.dropFirst(2), radix: 16) { return number }
        if clean.hasPrefix("0o"), let number = Int64(clean.dropFirst(2), radix: 8) { return number }
        if clean.hasPrefix("0b"), let number = Int64(clean.dropFirst(2), radix: 2) { return number }
        if let number = Int64(clean) { return number }
        if clean.contains(".") || clean.lowercased().contains("e"), let number = Double(clean), number.isFinite { return number }
        throw ToolError.invalid("TOML 数字超出范围或格式错误：\(text)")
    }
    private static func keys(_ raw: String) throws -> [String] {
        try splitTop(raw.trimmingCharacters(in: .whitespaces), character: ".").map { piece in
            let key = piece.trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("\"") || key.hasPrefix("'") { guard let value = try parseValue(key, depth: 0) as? String else { throw ToolError.invalid("TOML 键名错误") }; return value }
            guard !key.isEmpty, key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw ToolError.invalid("TOML 键名错误：\(key)") }; return key
        }
    }
    private static func quoteKey(_ key: String) -> String { key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil ? key : ((try? FormatTools.jsonString(key, compact: true)) ?? "\"\"") }
    private static func insert(_ dict: inout [String: Any], path: [String], value: Any) throws {
        guard let first = path.first else { throw ToolError.invalid("TOML 键不能为空") }
        if path.count == 1 { guard dict[first] == nil else { throw ToolError.invalid("TOML 重复键：\(first)") }; dict[first] = value; return }
        guard dict[first] == nil || dict[first] is [String: Any] else { throw ToolError.invalid("TOML 键与表冲突：\(first)") }
        var child = dict[first] as? [String: Any] ?? [:]; try insert(&child, path: Array(path.dropFirst()), value: value); dict[first] = child
    }
    private static func ensureTable(_ dict: inout [String: Any], path: [String]) throws {
        guard let first = path.first else { return }; guard dict[first] == nil || dict[first] is [String: Any] else { throw ToolError.invalid("TOML 表与已有值冲突：\(first)") }
        var child = dict[first] as? [String: Any] ?? [:]; try ensureTable(&child, path: Array(path.dropFirst())); dict[first] = child
    }
    private static func stripComment(_ text: String) -> String {
        var quote: Character?, escape = false; var result = ""
        for char in text {
            if escape { escape = false; result.append(char); continue }
            if char == "\\" && quote == "\"" { escape = true; result.append(char); continue }
            if char == quote { quote = nil } else if quote == nil && (char == "\"" || char == "'") { quote = char }
            if char == "#" && quote == nil { break }; result.append(char)
        }; return result
    }
    private static func brackets(_ text: String) -> Int { var quote: Character?, escape = false, depth = 0; for char in text { if escape { escape = false; continue }; if char == "\\" && quote == "\"" { escape = true; continue }; if char == quote { quote = nil } else if quote == nil && (char == "\"" || char == "'") { quote = char } else if quote == nil { if char == "[" || char == "{" { depth += 1 }; if char == "]" || char == "}" { depth -= 1 } } }; return depth }
    private static func splitPosition(_ text: String, character: Character) -> String.Index? { var quote: Character?, escape = false, depth = 0; for index in text.indices { let char = text[index]; if escape { escape = false; continue }; if char == "\\" && quote == "\"" { escape = true; continue }; if char == quote { quote = nil } else if quote == nil && (char == "\"" || char == "'") { quote = char } else if quote == nil { if char == character && depth == 0 { return index }; if char == "[" || char == "{" { depth += 1 }; if char == "]" || char == "}" { depth -= 1 } } }; return nil }
    private static func splitTop(_ text: String, character: Character) throws -> [String] {
        var remaining = text, parts: [String] = []
        while let position = splitPosition(remaining, character: character) { parts.append(String(remaining[..<position])); remaining = String(remaining[remaining.index(after: position)...]) }; parts.append(remaining); return parts
    }
}
