import SwiftUI
import AppKit
import MComCore

struct DiffToolView: View {
    @ObservedObject var model: ToolModel
    @State private var mode = "编辑输入"
    @State private var change = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var result: TextDiffResult? { model.diffResult }
    private var changedInput: Bool { result.map { $0.original != model.input || $0.revised != model.secondary } ?? false }
    var body: some View {
        BoundedToolWorkspace {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 12) {
                    HStack(spacing: 12) {
                        Picker("显示模式", selection: $mode) { Text("编辑输入").tag("编辑输入"); Text("高亮对比").tag("高亮对比") }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                        Spacer(minLength: 8)
                        if mode == "高亮对比", let result {
                            Text("−\(result.removed) 行").foregroundStyle(.red)
                            Text("+\(result.added) 行").foregroundStyle(.green)
                            Divider().frame(height: 18)
                            Button { change = max(0, change - 1) } label: { Image(systemName: "chevron.up") }.disabled(change == 0 || result.changeRows.isEmpty).help("上一处差异")
                            Text(result.changeRows.isEmpty ? L10n.text("无差异") : "\(change + 1) / \(result.changeRows.count)").monospacedDigit().foregroundStyle(.secondary)
                            Button { change = min(result.changeRows.count - 1, change + 1) } label: { Image(systemName: "chevron.down") }.disabled(change >= result.changeRows.count - 1).help("下一处差异")
                        } else { Text("并排编辑两段文本，然后比较").foregroundStyle(.secondary) }
                    }.font(.caption).controlSize(.small)
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
            }
        } workspace: {
            if mode == "编辑输入" {
                HSplitView {
                    inputPanel("原文本", text: $model.input, example: true).frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    inputPanel("新文本", text: $model.secondary, example: false).frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let result {
                VStack(spacing: 0) {
                    if changedInput { Label("输入已修改，点击“比较”刷新高亮。", systemImage: "pencil.circle").font(.caption).foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading); Divider() }
                    HStack {
                        Label("原文本", systemImage: "minus.circle").foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                        Label("新文本", systemImage: "plus.circle").foregroundStyle(.green).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.headline).padding(14)
                    Divider()
                    DiffComparisonView(result: result, focusRow: result.changeRows.indices.contains(change) ? result.changeRows[change] : nil).frame(maxWidth: .infinity, maxHeight: .infinity)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5)))
            } else {
                VStack(spacing: 12) { Image(systemName: "arrow.left.arrow.right").font(.system(size: 30)).foregroundStyle(.tertiary); Text("编辑输入后点击“比较”").foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            HStack(spacing: 12) {
                Text("行号对齐 · 红色删除 / 绿色新增 · 行内高亮修改").font(.caption2).foregroundStyle(.secondary).help("按行比较；CRLF、CR、NEL 和 Unicode 行/段分隔符统一为 LF。空格与大小写参与比较。输入总量最多 2 MiB，单行最多 50,000 个 UTF-16 单元。")
                Spacer(minLength: 0)
                if model.busy { ProgressView().controlSize(.small) }
                CopyFeedbackButton(text: model.output, title: "复制差异").controlSize(.small)
                Button { model.saveOutput() } label: { Image(systemName: "square.and.arrow.up") }.help("导出差异文本").disabled(model.output.isEmpty)
                Button { mode = "高亮对比"; change = 0; model.run() } label: { Label("比较", systemImage: "arrow.left.arrow.right").frame(minWidth: 70) }.buttonStyle(.borderedProminent).disabled(model.busy).keyboardShortcut(.return, modifiers: .command)
            }
        }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: mode)
            .onAppear { if result != nil { mode = "高亮对比" } }
    }
    private func inputPanel(_ title: String, text: Binding<String>, example: Bool) -> some View {
        WorkspacePanel(padding: 0) {
            VStack(spacing: 0) {
                HStack { Text(L10n.text(title)).font(.headline); Spacer(); if example { Button("示例", action: model.example) }; Button { importText(text) } label: { Image(systemName: "square.and.arrow.down") }.help("导入\(L10n.text(title))"); Button { text.wrappedValue = "" } label: { Image(systemName: "trash") }.help("清空\(L10n.text(title))") }.controlSize(.small).padding(14)
                Divider(); CodeEditor(text: text).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12))
    }
    private func importText(_ binding: Binding<String>) { do { if let data = try FileActions.open() { guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("文件不是 UTF-8 文本") }; binding.wrappedValue = text } } catch { model.error = error.localizedDescription } }
}

private extension NSAttributedString.Key { static let diffLineColor = NSAttributedString.Key("MComTool.diffLineColor") }

private final class DiffLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, _, container, range, _ in
            let index = self.characterIndexForGlyph(at: range.location)
            if let storage = self.textStorage, index < storage.length,
               let color = storage.attribute(.diffLineColor, at: index, effectiveRange: nil) as? NSColor {
                color.setFill()
                let width = container.textView?.bounds.width ?? rect.width
                NSRect(x: 0, y: rect.minY + origin.y, width: width, height: rect.height).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

private final class DiffSplitView: NSSplitView {
    private var distributed = false
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func layout() {
        super.layout()
        if !distributed, bounds.width > 1, arrangedSubviews.count == 2 {
            distributed = true
            setPosition((bounds.width - dividerThickness) / 2, ofDividerAt: 0)
        }
        for case let scroll as NSScrollView in arrangedSubviews {
            guard let text = scroll.documentView as? NSTextView, let manager = text.layoutManager, let container = text.textContainer else { continue }
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            text.setFrameSize(NSSize(width: max(scroll.contentSize.width, used.width + 24), height: max(scroll.contentSize.height, used.height + 24)))
        }
    }
}

private struct DiffComparisonView: NSViewRepresentable {
    let result: TextDiffResult
    let focusRow: Int?
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> DiffSplitView {
        let split = DiffSplitView(); split.isVertical = true; split.dividerStyle = .thin
        for _ in 0..<2 {
            let storage = NSTextStorage(), layout = DiffLayoutManager(), container = NSTextContainer(size: NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(layout); layout.addTextContainer(container); container.widthTracksTextView = false; container.heightTracksTextView = false
            let text = NSTextView(frame: .zero, textContainer: container)
            text.isEditable = false; text.isSelectable = true; text.isRichText = false; text.drawsBackground = true; text.backgroundColor = .textBackgroundColor
            text.isHorizontallyResizable = true; text.isVerticallyResizable = true; text.textContainerInset = NSSize(width: 12, height: 12)
            text.minSize = .zero; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true; scroll.documentView = text
            scroll.contentView.postsBoundsChangedNotifications = true; split.addArrangedSubview(scroll)
        }
        context.coordinator.install(split)
        return split
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DiffSplitView, context: Context) -> CGSize? {
        // The line-aligned documents may be large in either direction. Only
        // their scroll views grow; the comparison keeps its assigned viewport.
        CGSize(width: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 640,
               height: proposal.height.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 240)
    }
    func updateNSView(_ view: DiffSplitView, context: Context) {
        if context.coordinator.original != result.original || context.coordinator.revised != result.revised || context.coordinator.original == nil {
            context.coordinator.original = result.original; context.coordinator.revised = result.revised; context.coordinator.focus = nil
            let digits = max(3, String(max(result.rows.compactMap { $0.old?.line }.max() ?? 0, result.rows.compactMap { $0.new?.line }.max() ?? 0)).count)
            for (side, scroll) in view.arrangedSubviews.compactMap({ $0 as? NSScrollView }).enumerated() {
                guard let text = scroll.documentView as? NSTextView else { continue }
                let contents = NSMutableAttributedString(string: "")
                let paragraph = NSMutableParagraphStyle(); paragraph.minimumLineHeight = 19; paragraph.maximumLineHeight = 19; paragraph.lineBreakMode = .byClipping
                let base: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
                for (index, row) in result.rows.enumerated() {
                    let cell = side == 0 ? row.old : row.new
                    let changed = row.kind != .equal
                    let tint = side == 0 ? NSColor.systemRed : NSColor.systemGreen
                    let number = cell.map { String($0.line) } ?? ""
                    let prefix = String(repeating: " ", count: max(0, digits - number.count)) + number + (changed && cell != nil ? side == 0 ? " −  " : " +  " : "    ")
                    let line = NSMutableAttributedString(string: prefix + (cell?.text ?? "") + (index == result.rows.count - 1 ? "" : "\n"), attributes: base)
                    line.addAttribute(.foregroundColor, value: changed && cell != nil ? tint : NSColor.secondaryLabelColor, range: NSRange(location: 0, length: prefix.utf16.count))
                    if changed {
                        line.addAttribute(.diffLineColor, value: cell == nil ? NSColor.quaternaryLabelColor.withAlphaComponent(0.06) : tint.withAlphaComponent(0.10), range: NSRange(location: 0, length: line.length))
                        for highlight in cell?.highlights ?? [] where highlight.length > 0 { line.addAttribute(.backgroundColor, value: tint.withAlphaComponent(0.30), range: NSRange(location: prefix.utf16.count + highlight.location, length: highlight.length)) }
                    }
                    contents.append(line)
                }
                text.textStorage?.setAttributedString(contents); text.layoutManager?.ensureLayout(for: text.textContainer!); text.needsDisplay = true
            }
            view.needsLayout = true; view.layoutSubtreeIfNeeded()
        }
        if let focusRow, context.coordinator.focus != focusRow {
            context.coordinator.focus = focusRow
            if let scroll = view.arrangedSubviews.first as? NSScrollView {
                let y = min(max(0, CGFloat(focusRow) * 19), max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentSize.height))
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }
    final class Coordinator {
        var original: String?, revised: String?, focus: Int?
        var observations: [NSObjectProtocol] = []
        var syncing = false
        func install(_ split: NSSplitView) {
            let panes = split.arrangedSubviews.compactMap { $0 as? NSScrollView }
            for (index, scroll) in panes.enumerated() {
                observations.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self, weak split] _ in
                    guard let self, let split, !self.syncing, let other = split.arrangedSubviews[1 - index] as? NSScrollView else { return }
                    self.syncing = true
                    let clip = other.contentView
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: scroll.contentView.bounds.origin.y)); other.reflectScrolledClipView(clip)
                    self.syncing = false
                })
            }
        }
        deinit { observations.forEach(NotificationCenter.default.removeObserver) }
    }
}
