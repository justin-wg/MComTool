import SwiftUI

/// Navigation owns the viewport; native editors, lists and split views must not
/// pass their document fitting sizes back to the window's minimum-size request.
struct ToolViewport<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        GeometryReader { viewport in
            content
                .frame(width: max(0, viewport.size.width), height: max(0, viewport.size.height), alignment: .topLeading)
                .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
}

struct WorkspacePanel<Content: View>: View {
    var padding: CGFloat
    private let content: Content
    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) { self.padding = padding; self.content = content() }
    var body: some View {
        content.padding(padding)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor).opacity(0.55)))
    }
}

struct MotionButtonStyle: ButtonStyle {
    var accent: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(accent.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(hovering ? 0.3 : 0)))
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct CopyFeedbackButton: View {
    var text: String
    var title = "复制"
    var iconOnly = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    var body: some View {
        Button {
            FileActions.copy(text); copied = true; resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                guard !Task.isCancelled else { return }; copied = false
            }
        } label: {
            if iconOnly { Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16) }
            else { Label(L10n.text(copied ? "已复制" : title), systemImage: copied ? "checkmark" : "doc.on.doc").frame(minWidth: 66) }
        }
        .foregroundStyle(copied ? Color.green : .primary)
        .disabled(text.isEmpty)
        .help(L10n.text(copied ? "已复制到剪贴板" : title))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: copied)
        .onDisappear { resetTask?.cancel(); copied = false }
    }
}

struct ToolIconBadge: View {
    var icon: String
    var color: Color = .accentColor
    var size: CGFloat = 36
    var body: some View { Image(systemName: icon).font(.system(size: size * 0.45, weight: .medium)).foregroundStyle(color).frame(width: size, height: size).background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: size * 0.25)) }
}
