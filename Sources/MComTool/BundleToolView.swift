import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

@MainActor
final class BundleToolModel: ObservableObject {
    @Published var report: BundleInspection?
    @Published var busy = false
    @Published var error: String?
    @Published var outputTab = "签名"
    var output: String {
        guard let report else { return "" }
        switch outputTab { case "Info.plist": return report.infoXML; case "Entitlements": return report.entitlementsXML; default: return report.signatureReport }
    }
    func choose() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "选择 .app 应用包以检查元信息和代码签名"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inspect(url)
    }
    func refresh() { if let url = report?.url { inspect(url) } }
    private func inspect(_ url: URL) {
        guard !busy else { return }; busy = true; error = nil
        Task {
            do { report = try await Task.detached(priority: .userInitiated) { try SystemInspectionTools.inspectBundle(url) }.value }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func save() {
        do { try FileActions.save(Data(output.utf8), name: outputTab == "Info.plist" ? "Info.plist" : outputTab == "Entitlements" ? "entitlements.plist" : "app-signature.txt", type: outputTab == "签名" ? .plainText : .propertyList) }
        catch { self.error = error.localizedDescription }
    }
}

struct BundleToolView: View {
    @ObservedObject var model: BundleToolModel
    var body: some View {
        BoundedToolWorkspace(padding: 18, minimumWorkspaceHeight: 210) {
            VStack(spacing: 14) {
                WorkspacePanel(padding: 14) {
                    HStack(spacing: 14) {
                        if let report = model.report { Image(nsImage: NSWorkspace.shared.icon(forFile: report.url.path)).resizable().frame(width: 48, height: 48) }
                        else { ToolIconBadge(icon: "app.badge", color: .indigo, size: 48) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.report?.name ?? "选择 macOS 应用包").font(.headline).lineLimit(1)
                            Text(model.report?.url.path ?? "检查 Info.plist、架构、代码签名与 Entitlements").font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if model.busy { ProgressView().controlSize(.small) }
                        Button("重新检查", action: model.refresh).disabled(model.busy || model.report == nil)
                        Button("选择 .app", action: model.choose).buttonStyle(.borderedProminent).disabled(model.busy)
                    }
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
                if let report = model.report {
                    WorkspacePanel {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), alignment: .leading)], alignment: .leading, spacing: 14) {
                            metadata("Bundle ID", report.bundleID)
                            metadata("版本 / Build", "\(report.version) / \(report.build)")
                            metadata("可执行文件", report.executable)
                            metadata("架构", report.architectures.joined(separator: ", "))
                        }
                    }
                }
            }
        } workspace: {
            WorkspacePanel(padding: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Picker("检查内容", selection: $model.outputTab) { ForEach(["签名", "Info.plist", "Entitlements"], id: \.self) { Text($0).tag($0) } }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 330)
                        Spacer(minLength: 8)
                        CopyFeedbackButton(text: model.output, iconOnly: true)
                        Button(action: model.save) { Image(systemName: "square.and.arrow.up") }.disabled(model.output.isEmpty).help("导出检查结果")
                    }.padding(12)
                    Divider()
                    ZStack {
                        CodeEditor(text: Binding(get: { model.output }, set: { _ in }), editable: false)
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        if model.report == nil {
                            VStack(spacing: 10) { Image(systemName: "app.dashed").font(.system(size: 32)); Text("选择一个 .app 开始检查"); Text("只读取应用包，不会启动被检查应用。").font(.caption) }.foregroundStyle(.secondary).allowsHitTesting(false)
                        } else if model.outputTab == "Entitlements" && model.output.isEmpty {
                            Text("没有可读取的 Entitlements").font(.callout).foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }.frame(minHeight: 0, maxHeight: .infinity)
                }
            }.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if let report = model.report {
                    Label(report.signatureSummary, systemImage: report.signatureValid ? "checkmark.shield" : "shield.slash")
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else { Text("支持 Intel、Apple Silicon 与 Universal 应用") }
                Text("静态签名检查 · 不判断公证 / Gatekeeper")
            }.font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func metadata(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(label).font(.caption).foregroundStyle(.secondary); Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(2) }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
