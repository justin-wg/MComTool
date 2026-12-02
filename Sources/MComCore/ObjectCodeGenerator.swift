import Foundation
import CoreFoundation

public enum ObjectCodeLanguage: String, CaseIterable, Identifiable, Sendable {
    case swift = "Swift · Codable", typescript = "TypeScript · interface", kotlin = "Kotlin · data class"
    case java = "Java · POJO", csharp = "C# · System.Text.Json", go = "Go · struct", python = "Python · dataclass"
    public var id: String { rawValue }
    public var fileExtension: String {
        switch self { case .swift: return "swift"; case .typescript: return "ts"; case .kotlin: return "kt"; case .java: return "java"; case .csharp: return "cs"; case .go: return "go"; case .python: return "py" }
    }
}

public struct ObjectCodeGenerationResult: Sendable {
    public let code: String
    public let notes: [String]
    public let rootName: String
    public let fileExtension: String
    public let typeCount: Int
}

/// Infers a bounded sample schema. Generated declarations are intentionally not a schema validator.
public enum ObjectCodeGenerator {
    public static let inputLimit = 1024 * 1024

    public static func generate(_ input: String, from format: DocumentFormat = .json, language: ObjectCodeLanguage = .swift, rootName: String = "Root") throws -> ObjectCodeGenerationResult {
        guard input.utf8.count <= inputLimit else { throw ToolError.invalid("对象类生成输入上限为 1 MiB") }
        guard rootName.utf8.count <= 256 else { throw ToolError.invalid("根类型名称上限为 256 字节") }
        let json = format == .json ? input : try FormatTools.convert(input, from: format, to: .json)
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        guard value is [String: Any] || value is [Any] else { throw ToolError.invalid("顶层需要对象或数组；标量值请先放入对象中") }
        var inferrer = SchemaInferrer()
        let schema = try inferrer.infer(value, depth: 0)
        var builder = DeclarationBuilder()
        let name = builder.uniqueType(identifier(rootName, upper: true, fallback: "Root"))
        let root: CodeType
        if case .object(let fields) = schema { root = try builder.object(fields, name: name, reserved: true) }
        else { root = try builder.convert(schema, suggested: name) }
        var notes: [String] = []
        if name != rootName { notes.append("根类型名称已规范为 \(name)，以避免非法字符、关键字或标准库名称冲突。") }
        collectNotes(schema, path: "$", into: &notes)
        if notes.count > 16 { notes = Array(notes.prefix(16)) + ["其余不可推断字段同样使用通用 JSON 类型。"] }
        notes.append("类型基于当前样本推断；对象数组会合并字段，样本中缺失的字段设为可选。不会验证必填字段或自动识别日期字符串。")
        if format == .xml { notes.append("XML 沿用格式转换规则：保留根元素、@attributes 与 #text；元素文本按字符串推断。") }
        if format == .toml { notes.append("TOML 支持当前格式工具的子集；日期和时间映射为字符串。") }
        switch language {
        case .swift: notes.append("使用 Foundation Codable；通用字段由生成的 JSONValue 承载。整数使用 Int64。")
        case .typescript: notes.append("interface 只提供静态类型；运行时仍需 JSON.parse 或校验器。JavaScript number 无法精确表示超过 2^53 − 1 的整数。")
        case .kotlin: notes.append("生成代码仅依赖 Kotlin 标准库。JSON_KEYS 保存属性到原始键的映射，接入 JSON 序列化器时需按此表配置；Any? 不自动转换为嵌套对象。")
        case .java: notes.append("生成 Java 11+ 纯 POJO，仅依赖标准库。JSON_KEYS 保存属性到原始键的映射，接入 JSON 序列化器时需按此表配置。")
        case .csharp: notes.append("适用于 C# 10+ / .NET 6+，使用 System.Text.Json；JsonPropertyName 保留原始键。")
        case .go: notes.append("适用于 Go 1.18+。生成 MarshalJSON / UnmarshalJSON 以完整保留包括逗号、引号在内的原始键；可选字段使用指针。")
        case .python: notes.append("适用于 Python 3.10+。dataclass 的 metadata.json_key 保存原始键；接入 JSON 序列化时需按该元数据映射，标准库不会自动实例化嵌套 dataclass。")
        }
        let code = CodeRenderer(language: language, rootName: name, root: root, declarations: builder.declarations).render()
        guard code.utf8.count <= 2 * 1024 * 1024 else { throw ToolError.invalid("生成代码超过 2 MiB 上限，请减少样本字段") }
        return ObjectCodeGenerationResult(code: code, notes: notes, rootName: name, fileExtension: language.fileExtension, typeCount: builder.declarations.count)
    }
}

private struct SchemaField { var type: SampleType; var optional: Bool }
private indirect enum SampleType {
    case null, unknown, mixed, boolean, integer, floating, string
    case array(SampleType), object([String: SchemaField]), nullable(SampleType)
}

private struct SchemaInferrer {
    private var nodes = 0
    mutating func infer(_ value: Any, depth: Int) throws -> SampleType {
        nodes += 1
        guard nodes <= 50_000 else { throw ToolError.invalid("样本节点上限为 50,000，请减少数组样本") }
        guard depth <= 48 else { throw ToolError.invalid("对象嵌套层级上限为 48") }
        if value is NSNull { return .null }
        if let object = value as? [String: Any] {
            guard object.count <= 512 else { throw ToolError.invalid("单个对象字段上限为 512") }
            var fields: [String: SchemaField] = [:]
            for key in object.keys.sorted() { fields[key] = SchemaField(type: try infer(object[key]!, depth: depth + 1), optional: false) }
            return .object(fields)
        }
        if let array = value as? [Any] {
            var element = SampleType.unknown
            for value in array { let inferred = try infer(value, depth: depth + 1); element = try merge(element, inferred) }
            return .array(element)
        }
        if value is String { return .string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .boolean }
            let kind = String(cString: number.objCType)
            if kind == "f" || kind == "d" || number is NSDecimalNumber { return .floating }
            guard Int64(number.stringValue) != nil else { return .mixed }
            return .integer
        }
        throw ToolError.invalid("样本中存在无法识别的值类型")
    }

    private func merge(_ a: SampleType, _ b: SampleType) throws -> SampleType {
        switch (a, b) {
        case (.unknown, _): return b
        case (_, .unknown): return a
        case (.mixed, _), (_, .mixed): return .mixed
        case (.null, .null): return .null
        case (.null, .nullable), (.nullable, .null): return a.isNull ? b : a
        case (.null, _): return .nullable(b)
        case (_, .null): return .nullable(a)
        case (.nullable(let x), .nullable(let y)): return .nullable(try merge(x, y))
        case (.nullable(let x), _): return .nullable(try merge(x, b))
        case (_, .nullable(let y)): return .nullable(try merge(a, y))
        case (.boolean, .boolean): return .boolean
        case (.string, .string): return .string
        case (.integer, .integer): return .integer
        case (.floating, .floating), (.integer, .floating), (.floating, .integer): return .floating
        case (.array(let x), .array(let y)): return .array(try merge(x, y))
        case (.object(let x), .object(let y)):
            let keys = Set(x.keys).union(y.keys)
            guard keys.count <= 512 else { throw ToolError.invalid("合并后的对象字段超过 512 个") }
            var result: [String: SchemaField] = [:]
            for key in keys {
                if let left = x[key], let right = y[key] { result[key] = SchemaField(type: try merge(left.type, right.type), optional: left.optional || right.optional) }
                else { let existing = x[key] ?? y[key]!; result[key] = SchemaField(type: existing.type, optional: true) }
            }
            return .object(result)
        default: return .mixed
        }
    }
}
private extension SampleType { var isNull: Bool { if case .null = self { return true }; return false } }

private func collectNotes(_ type: SampleType, path: String, into notes: inout [String]) {
    guard notes.count <= 32 else { return }
    switch type {
    case .null: notes.append("\(path)：只有 null 样本，无法推断非空类型。")
    case .unknown: notes.append("\(path)：空数组无法推断元素类型，使用通用类型。")
    case .mixed: notes.append("\(path)：存在混合类型或超出 Int64 的整数，使用通用类型。")
    case .nullable(let value): collectNotes(value, path: path, into: &notes)
    case .array(let value): collectNotes(value, path: path + "[]", into: &notes)
    case .object(let fields): for key in fields.keys.sorted() { collectNotes(fields[key]!.type, path: path + "[" + literal(key) + "]", into: &notes) }
    default: break
    }
}

private indirect enum CodeType {
    case any, null, boolean, integer, floating, string, array(CodeType), reference(String), nullable(CodeType)
    var nullable: Bool { if case .nullable = self { return true }; if case .null = self { return true }; return false }
    var base: CodeType { if case .nullable(let type) = self { return type.base }; return self }
    var needsJSONValue: Bool {
        switch self { case .any, .null: return true; case .array(let t), .nullable(let t): return t.needsJSONValue; default: return false }
    }
}
private struct CodeField { let original: String; let name: String; let type: CodeType; let optional: Bool }
private struct CodeDeclaration { let name: String; var fields: [CodeField] }

private struct DeclarationBuilder {
    var declarations: [CodeDeclaration] = []
    private var usedTypes = Set<String>()
    mutating func uniqueType(_ suggestion: String) -> String {
        var base = suggestion.count <= 80 ? suggestion : String(suggestion.prefix(80))
        if reservedTypes.contains(base) || reservedWords.contains(base.lowercased()) { base += "Model" }
        var name = base, suffix = 2
        while usedTypes.contains(name) { name = base + String(suffix); suffix += 1 }
        usedTypes.insert(name); return name
    }
    mutating func object(_ fields: [String: SchemaField], name: String, reserved: Bool = false) throws -> CodeType {
        guard declarations.count < 256 else { throw ToolError.invalid("嵌套对象类型上限为 256") }
        let name = reserved ? name : uniqueType(name)
        let index = declarations.count; declarations.append(CodeDeclaration(name: name, fields: []))
        var output: [CodeField] = [], used = Set<String>()
        for key in fields.keys.sorted() {
            let base = identifier(key, upper: false, fallback: "field")
            let guarded = upperFirst(base) == name || ["MarshalJSON", "UnmarshalJSON"].contains(upperFirst(base)) ? base + "Value" : base
            var property = guarded, suffix = 2
            while used.contains(property) { property = guarded + String(suffix); suffix += 1 }
            used.insert(property)
            let field = fields[key]!
            output.append(CodeField(original: key, name: property, type: try convert(field.type, suggested: name + upperFirst(property)), optional: field.optional))
        }
        declarations[index].fields = output
        return .reference(name)
    }
    mutating func convert(_ type: SampleType, suggested: String) throws -> CodeType {
        switch type {
        case .null: return .null
        case .unknown, .mixed: return .any
        case .boolean: return .boolean
        case .integer: return .integer
        case .floating: return .floating
        case .string: return .string
        case .array(let element): return .array(try convert(element, suggested: suggested + "Item"))
        case .nullable(let type): return .nullable(try convert(type, suggested: suggested))
        case .object(let fields): return try object(fields, name: suggested)
        }
    }
}

private let reservedWords = Set(("abstract actual actor annotation any as assert associatedtype async await base bool boolean borrowing break byte case catch chan char class companion const constructor consuming continue convenience crossinline data decimal default defer def del delete distributed do double dynamic elif else enum event except expect explicit export extends extension extern fallthrough false field final finally fixed float for foreach from fun func function get global go goto if implements implicit import in indirect infix init inline inner inout instanceof int interface internal is isolated lambda lateinit lazy let lock long macro map match mutating namespace native new nil noinline none nonisolated nonlocal nonmutating not null object open operator or out override package params pass permits precedencegroup private protected protocol public raise range readonly record ref reified repeat required return sbyte sealed select self sending set short signed sizeof some static strictfp string struct subscript super suspend switch synchronized tailrec this throw throws trait transient true try type typeof typealias uint ulong unchecked union unowned unsafe ushort using val var vararg virtual void volatile weak when where while with yield" ).split(separator: " ").map(String.init))
private let reservedTypes = Set(["Swift", "Array", "String", "Int", "Int64", "Double", "Bool", "Boolean", "Long", "Object", "Any", "List", "Map", "Optional", "Data", "JSONValue", "JsonElement", "Codable", "Decodable", "Encodable", "CodingKeys", "Decoder", "Encoder", "CodingKey", "JsonPropertyName", "JsonPropertyNameAttribute", "System", "ArrayList"])
private func identifier(_ input: String, upper: Bool, fallback: String) -> String {
    let words = input.split { !$0.isASCII || !$0.isLetter && !$0.isNumber }.map(String.init)
    var name = words.enumerated().map { index, word in upper || index > 0 ? upperFirst(word) : lowerFirst(word) }.joined()
    if name.isEmpty { name = fallback }
    if name.first?.isNumber == true { name = (upper ? "Model" : "field") + name }
    if reservedWords.contains(name.lowercased()) || reservedTypes.contains(name) { name += upper ? "Model" : "Value" }
    if name.count > 80 { name = String(name.prefix(80)) }
    return name
}
private func upperFirst(_ value: String) -> String { guard let first = value.first else { return value }; return String(first).uppercased() + value.dropFirst() }
private func lowerFirst(_ value: String) -> String { guard let first = value.first else { return value }; return String(first).lowercased() + value.dropFirst() }
private func literal(_ value: String, kotlin: Bool = false) -> String {
    var text = "\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 0x22: text += "\\\""
        case 0x5C: text += "\\\\"
        case 0x0A: text += "\\n"
        case 0x0D: text += "\\r"
        case 0x09: text += "\\t"
        case 0x24 where kotlin: text += "\\$"
        case 0...0x1F, 0x85, 0x2028, 0x2029: text += String(format: "\\u%04x", scalar.value)
        default: text.unicodeScalars.append(scalar)
        }
    }
    return text + "\""
}

private struct CodeRenderer {
    let language: ObjectCodeLanguage
    let rootName: String
    let root: CodeType
    let declarations: [CodeDeclaration]
    var rootIsObject: Bool { if case .reference(let name) = root { return name == rootName }; return false }
    func render() -> String {
        switch language { case .swift: return swift(); case .typescript: return typescript(); case .kotlin: return kotlin(); case .java: return java(); case .csharp: return csharp(); case .go: return go(); case .python: return python() }
    }
    func type(_ value: CodeType, optional: Bool = false) -> String {
        let nullable = value.nullable || optional
        if case .nullable(let inner) = value { return type(inner, optional: true) }
        let name: String
        switch (language, value) {
        case (.swift, .any), (.swift, .null): name = "JSONValue"
        case (.swift, .boolean): name = "Bool"
        case (.swift, .integer): name = "Int64"
        case (.swift, .floating): name = "Double"
        case (.swift, .string): name = "String"
        case (.typescript, .any): name = "unknown"
        case (.typescript, .null): name = "null"
        case (.typescript, .boolean): name = "boolean"
        case (.typescript, .integer), (.typescript, .floating): name = "number"
        case (.typescript, .string): name = "string"
        case (.kotlin, .any), (.kotlin, .null): name = "Any?"
        case (.kotlin, .boolean): name = "Boolean"
        case (.kotlin, .integer): name = "Long"
        case (.kotlin, .floating): name = "Double"
        case (.kotlin, .string): name = "String"
        case (.java, .any), (.java, .null): name = "Object"
        case (.java, .boolean): name = "Boolean"
        case (.java, .integer): name = "Long"
        case (.java, .floating): name = "Double"
        case (.java, .string): name = "String"
        case (.csharp, .any), (.csharp, .null): name = "JsonElement"
        case (.csharp, .boolean): name = "bool"
        case (.csharp, .integer): name = "long"
        case (.csharp, .floating): name = "double"
        case (.csharp, .string): name = "string"
        case (.go, .any), (.go, .null): name = "any"
        case (.go, .boolean): name = "bool"
        case (.go, .integer): name = "int64"
        case (.go, .floating): name = "float64"
        case (.go, .string): name = "string"
        case (.python, .any), (.python, .null): name = "Any"
        case (.python, .boolean): name = "bool"
        case (.python, .integer): name = "int"
        case (.python, .floating): name = "float"
        case (.python, .string): name = "str"
        case (_, .reference(let name)): return suffix(name, nullable: nullable)
        case (_, .array(let item)):
            switch language {
            case .swift: name = "[\(type(item))]"
            case .typescript: name = "Array<\(type(item))>"
            case .kotlin, .java: name = "List<\(type(item))>"
            case .csharp: name = "List<\(type(item))>"
            case .go: name = "[]\(type(item))"
            case .python: name = "List[\(type(item))]"
            }
        default: name = "Any"
        }
        return suffix(name, nullable: nullable)
    }
    private func suffix(_ name: String, nullable: Bool) -> String {
        guard nullable else { return name }
        switch language {
        case .swift, .csharp: return name + "?"
        case .typescript: return name == "null" || name == "unknown" ? name : name + " | null"
        case .kotlin: return name.hasSuffix("?") ? name : name + "?"
        case .java: return name
        case .go: return name == "any" ? name : "*" + name
        case .python: return name == "Any" ? name : "Optional[" + name + "]"
        }
    }
    func swift() -> String {
        var blocks = ["import Foundation"]
        if !rootIsObject { blocks.append("typealias \(rootName) = \(type(root))") }
        for declaration in declarations {
            var lines = ["struct \(declaration.name): Codable {"]
            for field in declaration.fields { lines.append("    var \(field.name): \(type(field.type, optional: field.optional))") }
            if !declaration.fields.isEmpty {
                lines.append(""); lines.append("    enum CodingKeys: String, CodingKey {")
                for field in declaration.fields { lines.append("        case \(field.name) = \(swiftLiteral(field.original))") }
                lines.append("    }")
            }
            lines.append("}"); blocks.append(lines.joined(separator: "\n"))
        }
        if root.needsJSONValue || declarations.contains(where: { $0.fields.contains(where: { $0.type.needsJSONValue }) }) { blocks.append(swiftJSONValue) }
        return blocks.joined(separator: "\n\n") + "\n"
    }
    func typescript() -> String {
        var blocks = ["// Types are inferred from a sample; validate untrusted data at runtime."]
        if !rootIsObject { blocks.append("export type \(rootName) = \(type(root));") }
        for declaration in declarations {
            let fields = declaration.fields.map { "  \(literal($0.original))\($0.optional ? "?" : ""): \(type($0.type));" }
            blocks.append((["export interface \(declaration.name) {"] + fields + ["}"]).joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
    func kotlin() -> String {
        var blocks = ["// JSON_KEYS maps generated property names to original JSON keys.\n// Configure your serializer with this map; Kotlin stdlib does not decode JSON."]
        if !rootIsObject { blocks.append("typealias \(rootName) = \(type(root))") }
        for declaration in declarations {
            guard !declaration.fields.isEmpty else { blocks.append("class \(declaration.name)"); continue }
            let fields = declaration.fields.map { "    val \($0.name): \(type($0.type, optional: $0.optional))\($0.optional ? " = null" : "")" }
            let mapping = declaration.fields.map { "            \(literal($0.name, kotlin: true)) to \(literal($0.original, kotlin: true))" }.joined(separator: ",\n")
            blocks.append("data class \(declaration.name)(\n" + fields.joined(separator: ",\n") + "\n) {\n    companion object {\n        val JSON_KEYS: Map<String, String> = mapOf(\n" + mapping + "\n        )\n    }\n}")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
    func java() -> String {
        var lines = ["import java.util.List;", "import java.util.Map;"]
        if !rootIsObject { lines.append("import java.util.ArrayList;") }
        lines += ["", "// Configure the JSON serializer using JSON_KEYS (property name -> original key)."]
        lines.append("public class \(rootName)\(rootIsObject ? "" : " extends ArrayList<\(rootArrayElementType())>") {")
        if rootIsObject, let first = declarations.first { lines += javaMembers(first, indent: "    ") }
        for declaration in declarations where !rootIsObject || declaration.name != rootName {
            lines += ["", "    public static class \(declaration.name) {"]
            lines += javaMembers(declaration, indent: "        ")
            lines.append("    }")
        }
        lines.append("}"); return lines.joined(separator: "\n") + "\n"
    }
    private func rootArrayElementType() -> String {
        guard case .array(let item) = root else { return "Object" }
        if language != .java { return type(item) }
        func qualified(_ value: CodeType) -> String {
            switch value { case .reference(let name): return rootName + "." + name; case .array(let child): return "List<" + qualified(child) + ">"; case .nullable(let child): return qualified(child); default: return type(value) }
        }
        return qualified(item)
    }
    private func javaMembers(_ declaration: CodeDeclaration, indent: String) -> [String] {
        var lines: [String] = []
        if declaration.fields.isEmpty { lines.append(indent + "public static final Map<String, String> JSON_KEYS = Map.of();") }
        else {
            lines.append(indent + "public static final Map<String, String> JSON_KEYS = Map.ofEntries(")
            lines += declaration.fields.enumerated().map { index, field in indent + "    Map.entry(\(literal(field.name)), \(literal(field.original)))\(index == declaration.fields.count - 1 ? "" : ",")" }
            lines.append(indent + ");")
        }
        for field in declaration.fields { lines.append(indent + "private \(type(field.type)) \(field.name);") }
        for field in declaration.fields {
            let name = upperFirst(field.name), kind = type(field.type)
            lines += ["", indent + "public \(kind) get\(name)() { return \(field.name); }", indent + "public void set\(name)(\(kind) value) { this.\(field.name) = value; }"]
        }
        return lines
    }
    func csharp() -> String {
        var blocks = ["#nullable enable\nusing System.Collections.Generic;\nusing System.Text.Json;\nusing System.Text.Json.Serialization;"]
        if !rootIsObject { blocks.append("public class \(rootName) : List<\(rootArrayElementType())> { }") }
        for declaration in declarations {
            var lines = ["public class \(declaration.name)", "{"]
            for field in declaration.fields {
                lines.append("    [JsonPropertyName(\(literal(field.original)))]")
                let nullable = field.type.nullable || field.optional
                let initializer: String
                switch field.type.base { case .string, .array, .reference: initializer = nullable ? "" : " = default!;"; default: initializer = "" }
                lines.append("    public \(type(field.type, optional: field.optional)) \(upperFirst(field.name)) { get; set; }\(initializer)")
            }
            lines.append("}"); blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
    func go() -> String {
        var blocks = ["package models"]
        if !declarations.isEmpty { blocks.append("import (\n    \"encoding/json\"\n    \"fmt\"\n)") }
        if !rootIsObject { blocks.append("type \(rootName) \(type(root))") }
        for declaration in declarations {
            var lines = ["type \(declaration.name) struct {"]
            for field in declaration.fields { lines.append("    \(upperFirst(field.name)) \(type(field.type, optional: field.optional)) // JSON key: \(literal(field.original))") }
            lines += ["}", "", "func (value \(declaration.name)) MarshalJSON() ([]byte, error) {", "    fields := make(map[string]any)"]
            for field in declaration.fields {
                let assignment = "fields[\(goLiteral(field.original))] = value.\(upperFirst(field.name))"
                lines.append(field.optional ? "    if value.\(upperFirst(field.name)) != nil { \(assignment) }" : "    " + assignment)
            }
            lines += ["    return json.Marshal(fields)", "}", "", "func (value *\(declaration.name)) UnmarshalJSON(data []byte) error {", "    var fields map[string]json.RawMessage", "    if err := json.Unmarshal(data, &fields); err != nil { return err }", "    *value = \(declaration.name){}"]
            for field in declaration.fields {
                lines += ["    if raw, ok := fields[\(goLiteral(field.original))]; ok {", "        if err := json.Unmarshal(raw, &value.\(upperFirst(field.name))); err != nil {", "            return fmt.Errorf(\(goLiteral("invalid field " + field.original.replacingOccurrences(of: "%", with: "%%") + ": %w")), err)", "        }", "    }"]
            }
            // Empty declarations do not call fmt.Errorf, but fmt must remain used in the combined file.
            if declaration.fields.isEmpty { lines.append("    _ = fmt.Errorf") }
            lines += ["    return nil", "}"]; blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
    func python() -> String {
        var blocks = ["from __future__ import annotations\nfrom dataclasses import dataclass, field\nfrom typing import Any, List, Optional", "# metadata['json_key'] preserves original names; configure your JSON adapter accordingly."]
        for declaration in declarations {
            var lines = ["@dataclass(kw_only=True)", "class \(declaration.name):"]
            if declaration.fields.isEmpty { lines.append("    pass") }
            for field in declaration.fields {
                let parameters = (field.optional ? "default=None, " : "") + "metadata={\"json_key\": \(literal(field.original))}"
                lines.append("    \(field.name): \(type(field.type, optional: field.optional)) = field(\(parameters))")
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        if !rootIsObject { blocks.append("\(rootName) = \(type(root))") }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

private func swiftLiteral(_ value: String) -> String {
    var result = "\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 0x22: result += "\\\""
        case 0x5C: result += "\\\\"
        case 0x0A: result += "\\n"
        case 0x0D: result += "\\r"
        case 0x09: result += "\\t"
        case 0...0x1F, 0x2028, 0x2029: result += "\\u{\(String(scalar.value, radix: 16))}"
        default: result.unicodeScalars.append(scalar)
        }
    }
    return result + "\""
}
private func goLiteral(_ value: String) -> String { literal(value) }

private let swiftJSONValue = """
enum JSONValue: Codable {
    case null, bool(Bool), integer(Int64), number(Double), string(String)
    case array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { throw Swift.DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
"""
