import XCTest
@testable import MComCore

final class ObjectCodeGeneratorTests: XCTestCase {
    func testNestedObjectArraysMergeFieldsAndWidenNumbers() throws {
        let input = #"{"users":[{"id":1,"name":"A","profile":{"active":true}},{"id":2.5,"profile":null}]}"#
        let result = try ObjectCodeGenerator.generate(input, rootName: "Response")
        XCTAssertEqual(result.rootName, "Response")
        XCTAssertEqual(result.typeCount, 3)
        XCTAssertTrue(result.code.contains("var users: [ResponseUsersItem]"))
        XCTAssertTrue(result.code.contains("var id: Double"))
        XCTAssertTrue(result.code.contains("var name: String?"))
        XCTAssertTrue(result.code.contains("var profile: ResponseUsersItemProfile?"))
        XCTAssertTrue(result.code.contains("var active: Bool"))
        XCTAssertFalse(result.code.contains("enum JSONValue"))
    }

    func testRootArraySupportsEveryLanguage() throws {
        let input = #"[{"id":1},{"id":2,"label":"two"}]"#
        for language in ObjectCodeLanguage.allCases {
            let result = try ObjectCodeGenerator.generate(input, language: language, rootName: "Records")
            XCTAssertEqual(result.typeCount, 1, language.rawValue)
            XCTAssertEqual(result.fileExtension, language.fileExtension)
            XCTAssertTrue(result.code.contains("RecordsItem"), language.rawValue)
        }
        XCTAssertTrue(try ObjectCodeGenerator.generate(input, language: .java, rootName: "Records").code.contains("extends ArrayList<Records.RecordsItem>"))
        XCTAssertTrue(try ObjectCodeGenerator.generate(input, language: .python, rootName: "Records").code.contains("Records = List[RecordsItem]"))
        XCTAssertTrue(try ObjectCodeGenerator.generate(input, language: .go, rootName: "Records").code.contains("type Records []RecordsItem"))
    }

    func testUnknownNullAndMixedSamplesRemainExplicit() throws {
        let input = #"{"nothing":null,"empty":[],"mixed":[1,"two",false],"nullable":[1,null]}"#
        let swift = try ObjectCodeGenerator.generate(input)
        XCTAssertTrue(swift.code.contains("var nothing: JSONValue?"))
        XCTAssertTrue(swift.code.contains("var empty: [JSONValue]"))
        XCTAssertTrue(swift.code.contains("var mixed: [JSONValue]"))
        XCTAssertTrue(swift.code.contains("var nullable: [Int64?]"))
        XCTAssertTrue(swift.code.contains("enum JSONValue: Codable"))
        XCTAssertTrue(swift.notes.contains(where: { $0.contains("空数组") }))
        XCTAssertTrue(swift.notes.contains(where: { $0.contains("只有 null") }))
        XCTAssertTrue(swift.notes.contains(where: { $0.contains("混合类型") }))
        let typescript = try ObjectCodeGenerator.generate(input, language: .typescript)
        XCTAssertTrue(typescript.code.contains(#""nothing": null;"#))
        XCTAssertTrue(typescript.code.contains(#""nullable": Array<number | null>;"#))
    }

    func testInvalidKeywordsAndCollidingNamesKeepOriginalKeys() throws {
        let input = #"{"class":true,"a-b":1,"a_b":"two","123":3,"中文":4,"root":5,"field":6}"#
        let swift = try ObjectCodeGenerator.generate(input)
        XCTAssertTrue(swift.code.contains("var classValue: Bool"))
        XCTAssertTrue(swift.code.contains("var aB: Int64"))
        XCTAssertTrue(swift.code.contains("var aB2: String"))
        XCTAssertTrue(swift.code.contains("var field123: Int64"))
        XCTAssertTrue(swift.code.contains("var fieldValue: Int64"))
        XCTAssertTrue(swift.code.contains(#"case aB = "a-b""#))
        XCTAssertTrue(swift.code.contains(#"case aB2 = "a_b""#))
        XCTAssertTrue(swift.code.contains("= \"中文\""))
        let csharp = try ObjectCodeGenerator.generate(input, language: .csharp)
        XCTAssertTrue(csharp.code.contains("long RootValue"))
        XCTAssertTrue(csharp.code.contains(#"[JsonPropertyName("a-b")]"#))
    }

    func testUnusualKeysUseLanguageSpecificEscapesAndExactGoMapping() throws {
        let object: [String: Any] = ["line\nfeed": 1, "dollar$variable": 2, "quotes\"\\": 3, "x,y`z": 4, "percent%key": 5, "tab\t": 6, "control\u{1}": 7, "nel\u{85}key": 8]
        let input = try FormatTools.jsonString(object)
        let swift = try ObjectCodeGenerator.generate(input)
        XCTAssertTrue(swift.code.contains(#""control\u{1}""#))
        let kotlin = try ObjectCodeGenerator.generate(input, language: .kotlin)
        XCTAssertTrue(kotlin.code.contains(#""dollar\$variable""#))
        let go = try ObjectCodeGenerator.generate(input, language: .go)
        XCTAssertTrue(go.code.contains(#"fields["x,y`z"]"#))
        XCTAssertTrue(go.code.contains("MarshalJSON()"))
        XCTAssertTrue(go.code.contains("UnmarshalJSON(data []byte)"))
        XCTAssertTrue(go.code.contains("percent%%key: %w"))
        XCTAssertFalse(go.code.contains("`json:"))
        XCTAssertTrue(try ObjectCodeGenerator.generate(input, language: .csharp).code.contains(#""nel\u0085key""#))
    }

    func testJavaKotlinAndPythonPublishKeyMappings() throws {
        let input = #"{"request-id":1,"class":"sample"}"#
        let java = try ObjectCodeGenerator.generate(input, language: .java)
        XCTAssertTrue(java.code.contains(#"Map.entry("requestId", "request-id")"#))
        XCTAssertTrue(java.code.contains("getRequestId()"))
        XCTAssertTrue(java.notes.contains(where: { $0.contains("序列化器") }))
        let kotlin = try ObjectCodeGenerator.generate(input, language: .kotlin)
        XCTAssertTrue(kotlin.code.contains(#""requestId" to "request-id""#))
        XCTAssertTrue(kotlin.code.contains("data class Root("))
        let python = try ObjectCodeGenerator.generate(input, language: .python)
        XCTAssertTrue(python.code.contains(#"metadata={"json_key": "request-id"}"#))
        XCTAssertTrue(python.code.contains("@dataclass(kw_only=True)"))
    }

    func testGoMethodNamesCannotCollideWithFields() throws {
        let result = try ObjectCodeGenerator.generate(#"{"marshalJSON":1,"UnmarshalJSON":2,"marshalJSONValue":3}"#, language: .go)
        XCTAssertTrue(result.code.contains("MarshalJSONValue int64"))
        XCTAssertTrue(result.code.contains("MarshalJSONValue2 int64"))
        XCTAssertTrue(result.code.contains("UnmarshalJSONValue int64"))
        XCTAssertFalse(result.code.contains("    MarshalJSON int64"))
        XCTAssertFalse(result.code.contains("    UnmarshalJSON int64"))
    }

    func testSwiftGoAndKotlinSpecificKeywordsAreRenamed() throws {
        let result = try ObjectCodeGenerator.generate(#"{"protocol":1,"extension":2,"associatedtype":3,"chan":4,"range":5,"select":6,"fun":7,"vararg":8}"#)
        for name in ["protocol", "extension", "associatedtype", "chan", "range", "select", "fun", "vararg"] {
            XCTAssertTrue(result.code.contains("var \(name)Value: Int64"), name)
            XCTAssertTrue(result.code.contains("case \(name)Value = \"\(name)\""), name)
        }
    }

    func testEmptyObjectsAndArraysGenerateValidDeclarations() throws {
        XCTAssertTrue(try ObjectCodeGenerator.generate("{}", language: .kotlin).code.contains("class Root\n"))
        XCTAssertFalse(try ObjectCodeGenerator.generate("{}", language: .kotlin).code.contains("data class"))
        XCTAssertTrue(try ObjectCodeGenerator.generate("{}", language: .python).code.contains("    pass"))
        XCTAssertTrue(try ObjectCodeGenerator.generate("[]", language: .swift).code.contains("typealias Root = [JSONValue]"))
        XCTAssertTrue(try ObjectCodeGenerator.generate("[]", language: .java).code.contains("extends ArrayList<Object>"))
        let populated = try ObjectCodeGenerator.generate(#"{"samples":[[],[1,2]]}"#)
        XCTAssertTrue(populated.code.contains("var samples: [[Int64]]"))
        XCTAssertFalse(populated.notes.contains(where: { $0.contains("空数组") }))
    }

    func testXMLAndTOMLUseExistingConversions() throws {
        let xml = try ObjectCodeGenerator.generate(#"<device online="true"><name>Sensor</name><port>502</port></device>"#, from: .xml)
        XCTAssertTrue(xml.code.contains("var port: String"))
        XCTAssertTrue(xml.code.contains(#"= "@attributes""#))
        XCTAssertTrue(xml.notes.contains(where: { $0.contains("元素文本按字符串") }))
        let toml = try ObjectCodeGenerator.generate("name = \"Sensor\"\nport = 502\nenabled = true\n[network]\nhost = \"localhost\"", from: .toml)
        XCTAssertTrue(toml.code.contains("var port: Int64"))
        XCTAssertTrue(toml.code.contains("var enabled: Bool"))
        XCTAssertTrue(toml.code.contains("struct RootNetwork"))
    }

    func testNamesAndOutputAreDeterministic() throws {
        let input = #"{"name":"A","user-id":1,"child":{"name":"B"}}"#
        let result = try ObjectCodeGenerator.generate(input, rootName: "DeviceResponse")
        XCTAssertEqual(result.rootName, "DeviceResponse")
        XCTAssertEqual(result.code, try ObjectCodeGenerator.generate(input, rootName: "DeviceResponse").code)
        XCTAssertEqual(try ObjectCodeGenerator.generate(input, rootName: "class").rootName, "ClassModel")
        XCTAssertEqual(try ObjectCodeGenerator.generate(input, rootName: "123-user").rootName, "Model123User")
        XCTAssertEqual(try ObjectCodeGenerator.generate(input, rootName: "JSONValue").rootName, "JSONValueModel")
    }
    func testJSONValueErrorTypeUsesSwiftNamespace() throws {
        let result = try ObjectCodeGenerator.generate(#"{"value":null}"#, rootName: "DecodingError")
        XCTAssertTrue(result.code.contains("Swift.DecodingError.dataCorruptedError"))
        XCTAssertEqual(try ObjectCodeGenerator.generate(#"{"value":null}"#, rootName: "Swift").rootName, "SwiftModel")
    }
    func testNestedTypeNamesAvoidStandardLibraryTypes() throws {
        XCTAssertEqual(try ObjectCodeGenerator.generate(#"{"items":[1]}"#, language: .typescript, rootName: "Array").rootName, "ArrayModel")
        let swift = try ObjectCodeGenerator.generate(#"{"value":{},"mixed":[1,"x"]}"#, rootName: "JSON")
        XCTAssertTrue(swift.code.contains("struct JSONValueModel: Codable"))
        XCTAssertTrue(swift.code.contains("var mixed: [JSONValue]"))
        for language in [ObjectCodeLanguage.java, .kotlin, .csharp] {
            let result = try ObjectCodeGenerator.generate(#"{"element":{},"values":[1]}"#, language: language, rootName: "Json")
            XCTAssertTrue(result.code.contains("JsonElementModel"), language.rawValue)
            XCTAssertTrue(result.code.contains("List<"), language.rawValue)
        }
    }

    func testLimitsAndInvalidSourcesFailClearly() throws {
        XCTAssertThrowsError(try ObjectCodeGenerator.generate("null"))
        XCTAssertThrowsError(try ObjectCodeGenerator.generate("true"))
        XCTAssertThrowsError(try ObjectCodeGenerator.generate("{bad}"))
        XCTAssertThrowsError(try ObjectCodeGenerator.generate(String(repeating: " ", count: ObjectCodeGenerator.inputLimit + 1)))
        XCTAssertThrowsError(try ObjectCodeGenerator.generate("{}", rootName: String(repeating: "a", count: 257)))
        let deep = String(repeating: #"{"x":"#, count: 50) + "1" + String(repeating: "}", count: 50)
        XCTAssertThrowsError(try ObjectCodeGenerator.generate(deep))
        let wide = Dictionary(uniqueKeysWithValues: (0...512).map { ("key\($0)", $0) })
        XCTAssertThrowsError(try ObjectCodeGenerator.generate(FormatTools.jsonString(wide)))
        XCTAssertThrowsError(try ObjectCodeGenerator.generate(#"<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><a>&x;</a>"#, from: .xml))
    }
}
