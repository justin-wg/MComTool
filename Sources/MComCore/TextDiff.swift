import Foundation

public struct TextDiffCell: Equatable, Sendable {
    public let line: Int
    public let text: String
    public let highlights: [NSRange]
}
public struct TextDiffRow: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case equal, modified, removed, added }
    public let kind: Kind
    public let old: TextDiffCell?
    public let new: TextDiffCell?
}
public struct TextDiffResult: Sendable {
    public let original: String
    public let revised: String
    public let rows: [TextDiffRow]
    public let changeRows: [Int]
    public let removed: Int
    public let added: Int
    public var patch: String {
        var lines = ["--- 原文本", "+++ 新文本"]
        for row in rows {
            if row.kind == .equal { lines.append("  \(row.old?.text ?? "")") }
            else {
                if let old = row.old { lines.append("- \(old.text)") }
                if let new = row.new { lines.append("+ \(new.text)") }
            }
        }
        return lines.joined(separator: "\n")
    }
}

public enum TextDiff {
    /// Normalize line separators, then compare. Highlight offsets use UTF-16 for AppKit.
    public static func compare(_ original: String, _ revised: String) throws -> TextDiffResult {
        guard original.utf8.count + revised.utf8.count <= 2 * 1024 * 1024 else { throw ToolError.invalid("比较输入总量上限为 2 MiB，请分段比较") }
        func lines(_ text: String) -> [String] {
            guard !text.isEmpty else { return [] }
            return text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{0085}", with: "\n")
                .replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .components(separatedBy: "\n")
        }
        let a = lines(original), b = lines(revised)
        guard a.allSatisfy({ $0.utf16.count <= 50_000 }), b.allSatisfy({ $0.utf16.count <= 50_000 }) else {
            throw ToolError.invalid("单行长度上限为 50,000 个 UTF-16 编码单元，请分段比较")
        }
        guard a.count <= 2000, b.count <= 2000, a.count * b.count <= 1_000_000 else { throw ToolError.invalid("比较上限为 2000 行且行数乘积不超过 100 万，请分段比较") }
        var deleted: Set<Int> = [], inserted: Set<Int> = []
        for change in b.difference(from: a) {
            switch change { case .remove(let offset, _, _): deleted.insert(offset); case .insert(let offset, _, _): inserted.insert(offset) }
        }
        var rows: [TextDiffRow] = [], changes: [Int] = [], i = 0, j = 0, budget = 1_000_000
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, !deleted.contains(i), !inserted.contains(j) {
                rows.append(TextDiffRow(kind: .equal, old: TextDiffCell(line: i + 1, text: a[i], highlights: []), new: TextDiffCell(line: j + 1, text: b[j], highlights: [])))
                i += 1; j += 1; continue
            }
            var old: [(Int, String)] = [], new: [(Int, String)] = []
            while i < a.count && (deleted.contains(i) || j == b.count) { old.append((i + 1, a[i])); i += 1 }
            while j < b.count && (inserted.contains(j) || i == a.count) { new.append((j + 1, b[j])); j += 1 }
            guard !old.isEmpty || !new.isEmpty else { throw ToolError.invalid("无法对齐文本行") }
            changes.append(rows.count)
            for index in 0..<max(old.count, new.count) {
                let left = index < old.count ? old[index] : nil, right = index < new.count ? new[index] : nil
                let highlights: ([NSRange], [NSRange])
                if let left, let right { highlights = changedRanges(left.1, right.1, budget: &budget) }
                else { highlights = (left.map { [NSRange(location: 0, length: $0.1.utf16.count)] } ?? [], right.map { [NSRange(location: 0, length: $0.1.utf16.count)] } ?? []) }
                rows.append(TextDiffRow(kind: left == nil ? .added : right == nil ? .removed : .modified,
                                        old: left.map { TextDiffCell(line: $0.0, text: $0.1, highlights: highlights.0) },
                                        new: right.map { TextDiffCell(line: $0.0, text: $0.1, highlights: highlights.1) }))
            }
        }
        return TextDiffResult(original: original, revised: revised, rows: rows, changeRows: changes, removed: deleted.count, added: inserted.count)
    }

    private static func changedRanges(_ old: String, _ new: String, budget: inout Int) -> ([NSRange], [NSRange]) {
        let a = Array(old), b = Array(new)
        let cost = a.count * b.count
        var removed: Set<Int> = [], added: Set<Int> = []
        if a.count <= 2000, b.count <= 2000, cost <= min(200_000, budget) {
            budget -= cost
            for change in b.difference(from: a) {
                switch change { case .remove(let offset, _, _): removed.insert(offset); case .insert(let offset, _, _): added.insert(offset) }
            }
        } else {
            var prefix = 0, suffix = 0
            while prefix < min(a.count, b.count) && a[prefix] == b[prefix] { prefix += 1 }
            while suffix < min(a.count, b.count) - prefix && a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
            func middleRange(_ characters: [Character]) -> [NSRange] {
                let start = characters[..<prefix].reduce(0) { $0 + String($1).utf16.count }
                let length = characters[prefix..<(characters.count - suffix)].reduce(0) { $0 + String($1).utf16.count }
                return length == 0 ? [] : [NSRange(location: start, length: length)]
            }
            return (middleRange(a), middleRange(b))
        }
        func ranges(_ characters: [Character], indexes: Set<Int>) -> [NSRange] {
            var result: [NSRange] = [], position = 0
            for (index, character) in characters.enumerated() {
                let length = String(character).utf16.count
                if indexes.contains(index) {
                    if let last = result.last, NSMaxRange(last) == position { result[result.count - 1].length += length }
                    else { result.append(NSRange(location: position, length: length)) }
                }
                position += length
            }
            return result
        }
        return (ranges(a, indexes: removed), ranges(b, indexes: added))
    }
}
