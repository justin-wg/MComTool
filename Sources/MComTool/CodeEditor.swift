import SwiftUI
import AppKit

struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var editable = true
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CodeEditorScrollView(); scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false; scroll.autohidesScrollers = true; scroll.drawsBackground = true; scroll.backgroundColor = .textBackgroundColor
        let view = NSTextView(); view.isRichText = false; view.isEditable = editable; view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular); view.textColor = .textColor; view.backgroundColor = .textBackgroundColor
        view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false; view.isAutomaticTextReplacementEnabled = false; view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false; view.isGrammarCheckingEnabled = false; view.isAutomaticLinkDetectionEnabled = false
        view.isHorizontallyResizable = false; view.isVerticallyResizable = true; view.autoresizingMask = [.width]; view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 12, height: 12); view.minSize = NSSize(width: 0, height: 0); view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.delegate = context.coordinator; view.string = text; scroll.documentView = view
        return scroll
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        // Text belongs to the document view and scrolls inside the viewport. Its
        // length must not become the SwiftUI editor's ideal or minimum height.
        CGSize(width: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 320,
               height: proposal.height.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 160)
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = nsView.documentView as? NSTextView else { return }; view.isEditable = editable
        if view.string != text { let selected = view.selectedRange(); view.string = text; if selected.location <= (text as NSString).length { view.setSelectedRange(NSRange(location: selected.location, length: min(selected.length, (text as NSString).length - selected.location))) } }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) { if let view = notification.object as? NSTextView { parent.text = view.string } }
    }
}

private final class CodeEditorScrollView: NSScrollView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
}
