import XCTest
@testable import MComCore

final class TextDiffTests: XCTestCase {
    func testAlignedRowsAndIndependentHunks() throws {
        let result = try TextDiff.compare("a\nbefore\nc\nremove\ne", "a\nafter\nc\ne\nadded")
        XCTAssertEqual(result.rows.compactMap(\.old).map(\.text).joined(separator: "\n"), result.original)
        XCTAssertEqual(result.rows.compactMap(\.new).map(\.text).joined(separator: "\n"), result.revised)
        XCTAssertEqual(result.changeRows.count, 3)
        XCTAssertEqual(result.removed, 2); XCTAssertEqual(result.added, 2)
        XCTAssertTrue(result.patch.contains("- before")); XCTAssertTrue(result.patch.contains("+ after"))
    }
    func testUTF16RangesRespectEmojiAndCombiningCharacters() throws {
        let result = try TextDiff.compare("你好 👩🏽‍💻 café", "你好 👨‍💻 café")
        let old = try XCTUnwrap(result.rows.first?.old), new = try XCTUnwrap(result.rows.first?.new)
        XCTAssertEqual(old.highlights.count, 1); XCTAssertEqual(new.highlights.count, 1)
        XCTAssertEqual((old.text as NSString).substring(with: old.highlights[0]), "👩🏽‍💻")
        XCTAssertEqual((new.text as NSString).substring(with: new.highlights[0]), "👨‍💻")
    }
    func testEmptyAndTrailingNewlineAndLineEndings() throws {
        XCTAssertTrue(try TextDiff.compare("", "").rows.isEmpty)
        let addition = try TextDiff.compare("", "hello\n")
        XCTAssertEqual(addition.added, 2)
        XCTAssertEqual(addition.rows.count, 2)
        XCTAssertEqual(try TextDiff.compare("hello\r\nworld", "hello\nworld").changeRows.count, 0)
        XCTAssertEqual(try TextDiff.compare("hello", "hello\n").added, 1)
    }
    func testHugeLineFallbackAndLimit() throws {
        let old = String(repeating: "a", count: 10_000) + "x"
        let new = String(repeating: "a", count: 10_000) + "y"
        let result = try TextDiff.compare(old, new)
        XCTAssertEqual(result.rows[0].old?.highlights, [NSRange(location: 10_000, length: 1)])
        XCTAssertThrowsError(try TextDiff.compare(String(repeating: "a\n", count: 2001), "b"))
    }

    func testUnicodeLineSeparatorsAlignWithLF() throws {
        let result = try TextDiff.compare("a\r\nb\rc\u{0085}d\u{2028}e\u{2029}f", "a\nb\nc\nd\ne\nf")
        XCTAssertEqual(result.rows.count, 6)
        XCTAssertTrue(result.changeRows.isEmpty)
        XCTAssertEqual(result.removed, 0); XCTAssertEqual(result.added, 0)
        XCTAssertEqual(result.rows.compactMap(\.old).map(\.text), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(result.rows.compactMap(\.old).map(\.line), [1, 2, 3, 4, 5, 6])
        let trailing = try TextDiff.compare("hello\u{2029}", "hello\n")
        XCTAssertEqual(trailing.rows.count, 2); XCTAssertTrue(trailing.changeRows.isEmpty)
    }

    func testLongLineFallbackUsesOneUTF16Range() throws {
        let prefix = "👩🏽‍💻 " + String(repeating: "a", count: 4000)
        let suffix = " café"
        let original = prefix + String(repeating: "旧", count: 3000) + suffix
        let revised = prefix + String(repeating: "新", count: 2000) + suffix
        let result = try TextDiff.compare(original, revised)
        XCTAssertEqual(result.rows.first?.old?.highlights, [NSRange(location: prefix.utf16.count, length: 3000)])
        XCTAssertEqual(result.rows.first?.new?.highlights, [NSRange(location: prefix.utf16.count, length: 2000)])
        let insertion = try TextDiff.compare(prefix + suffix, prefix + "XYZ" + suffix)
        XCTAssertTrue(insertion.rows[0].old?.highlights.isEmpty == true)
        XCTAssertEqual(insertion.rows[0].new?.highlights, [NSRange(location: prefix.utf16.count, length: 3)])
    }

    func testInputBudgetAndUTF16LineLimit() throws {
        XCTAssertThrowsError(try TextDiff.compare(String(repeating: "a", count: 2 * 1024 * 1024), "b")) {
            XCTAssertEqual($0 as? ToolError, .invalid("比较输入总量上限为 2 MiB，请分段比较"))
        }
        XCTAssertThrowsError(try TextDiff.compare(String(repeating: "a", count: 50_001), "")) {
            XCTAssertEqual($0 as? ToolError, .invalid("单行长度上限为 50,000 个 UTF-16 编码单元，请分段比较"))
        }
        // Non-BMP scalars count as two UTF-16 units, regardless of Character count.
        XCTAssertThrowsError(try TextDiff.compare("", String(repeating: "😀", count: 25_001)))
        XCTAssertEqual(try TextDiff.compare(String(repeating: "a", count: 50_000), "").rows.count, 1)
        XCTAssertEqual(try TextDiff.compare(String(repeating: "😀", count: 25_000), "").rows.first?.old?.highlights, [NSRange(location: 0, length: 50_000)])
        let fullBudget = String(repeating: String(repeating: "a", count: 32_767) + "\n", count: 64)
        XCTAssertEqual(fullBudget.utf8.count, 2 * 1024 * 1024)
        XCTAssertEqual(try TextDiff.compare(fullBudget, "").rows.count, 65)
    }
}
