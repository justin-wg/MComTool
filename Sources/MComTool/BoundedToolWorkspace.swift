import SwiftUI

/// Measure controls and the footer in one pass, then give native views the
/// remaining viewport. No oversized first frame or later preference correction.
struct BoundedToolWorkspace<Header: View, Workspace: View, Footer: View>: View {
    var padding: CGFloat = 20
    var spacing: CGFloat = 14
    var minimumWorkspaceHeight: CGFloat = 200
    let header: Header
    let workspace: Workspace
    let footer: Footer

    init(padding: CGFloat = 20, spacing: CGFloat = 14, minimumWorkspaceHeight: CGFloat = 200,
         @ViewBuilder header: () -> Header,
         @ViewBuilder workspace: () -> Workspace,
         @ViewBuilder footer: () -> Footer) {
        self.padding = padding
        self.spacing = spacing
        self.minimumWorkspaceHeight = minimumWorkspaceHeight
        self.header = header()
        self.workspace = workspace()
        self.footer = footer()
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView(.vertical) {
                ToolWorkspaceLayout(viewportHeight: max(0, viewport.size.height - padding * 2),
                                    minimumWorkspaceHeight: minimumWorkspaceHeight, spacing: spacing) {
                    // Concrete containers preserve all three layout slots,
                    // including an empty footer or a conditional header.
                    VStack(alignment: .leading, spacing: 0) { header }
                    VStack(alignment: .leading, spacing: 0) { workspace }
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                    VStack(alignment: .leading, spacing: 0) { footer }
                }
                .frame(maxWidth: .infinity)
                .padding(padding)
            }
        }
    }
}

private struct ToolWorkspaceLayout: Layout {
    let viewportHeight: CGFloat
    let minimumWorkspaceHeight: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = max(0, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320)
        return CGSize(width: width, height: metrics(subviews, width: width).total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = metrics(subviews, width: bounds.width)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: sizes.header))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + sizes.header + spacing), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: sizes.workspace))
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + sizes.header + spacing + sizes.workspace + spacing), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: sizes.footer))
    }

    private func metrics(_ subviews: Subviews, width: CGFloat) -> (header: CGFloat, workspace: CGFloat, footer: CGFloat, total: CGFloat) {
        let proposal = ProposedViewSize(width: width, height: nil)
        let header = finiteHeight(subviews[0].sizeThatFits(proposal).height)
        let footer = finiteHeight(subviews[2].sizeThatFits(proposal).height)
        let chrome = header + footer + spacing * 2
        let workspace = max(minimumWorkspaceHeight, viewportHeight - chrome)
        return (header, workspace, footer, chrome + workspace)
    }

    private func finiteHeight(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
}
