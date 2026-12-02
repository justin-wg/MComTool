import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

private struct PropertyListInputSnapshot: Sendable {
    let text: String
    let format: String
}

private struct PropertyListTextResult: Sendable {
    let input: String
    let inputFormat: String
    let xml: String
    let json: String
    let metadata: String
    var preferredOutput: String? = nil
}

/// Only text / Data results cross back to MainActor; parsed Foundation objects stay on the worker.
private enum PropertyListWorker {
    static func object(_ snapshot: PropertyListInputSnapshot) throws -> Any {
        // Binary Data and typed values expand when rendered as editable JSON.
        guard snapshot.text.utf8.count <= 32 * 1024 * 1024 else { throw ToolError.invalid("可编辑文本超过 32 MB 上限") }
        return snapshot.format == "JSON" ? try PropertyListTools.parseJSON(snapshot.text) : try PropertyListTools.parse(Data(snapshot.text.utf8)).object
    }

    static func convert(_ snapshot: PropertyListInputSnapshot) throws -> PropertyListTextResult {
        let value = try object(snapshot)
        let xml = try PropertyListTools.xml(value), json = try PropertyListTools.json(value)
        return PropertyListTextResult(input: snapshot.format == "JSON" ? json : xml, inputFormat: snapshot.format, xml: xml, json: json, metadata: "校验通过 · XML \(xml.utf8.count.formatted()) B · JSON \(json.utf8.count.formatted()) B")
    }

    static func open(_ url: URL) throws -> PropertyListTextResult {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8 * 1024 * 1024 else { throw ToolError.invalid("文件超过 8 MB 上限") }
        let data = try Data(contentsOf: url)
        guard data.count <= 8 * 1024 * 1024 else { throw ToolError.invalid("文件超过 8 MB 上限") }
        if url.pathExtension.lowercased() == "json" {
            guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("JSON 文件需要 UTF-8 编码") }
            let result = try convert(PropertyListInputSnapshot(text: text, format: "JSON"))
            return PropertyListTextResult(input: text, inputFormat: "JSON", xml: result.xml, json: result.json, metadata: "\(url.lastPathComponent) · \(result.metadata)")
        }
        let document = try PropertyListTools.parse(data)
        let xml = try PropertyListTools.xml(document.object), json = try PropertyListTools.json(document.object)
        let binary = document.format == .binary
        guard (binary ? json : xml).utf8.count <= 32 * 1024 * 1024 else { throw ToolError.invalid("转换后的可编辑文本超过 32 MB 上限") }
        return PropertyListTextResult(input: binary ? json : xml, inputFormat: binary ? "JSON" : "XML plist", xml: xml, json: json, metadata: "\(url.lastPathComponent) · \(document.formatName) · \(document.rootDescription)", preferredOutput: binary ? "JSON" : nil)
    }

    static func export(_ snapshot: PropertyListInputSnapshot, format: String) throws -> Data {
        let value = try object(snapshot)
        if format == "JSON" { return Data(try PropertyListTools.json(value).utf8) }
        return try PropertyListTools.serialize(value, format: format == "Binary plist" ? .binary : .xml)
    }
}

@MainActor
final class PropertyListToolModel: ObservableObject {
    @Published var input = ""
    @Published var inputFormat = "XML plist"
    @Published var outputTab = "XML plist"
    @Published var outputXML = ""
    @Published var outputJSON = ""
    @Published var metadata = ""
    @Published var busy = false
    @Published var error: String?
    var output: String { outputTab == "JSON" ? outputJSON : outputXML }

    func convert(formatInput: Bool = false) {
        guard !busy else { return }
        let snapshot = PropertyListInputSnapshot(text: input, format: inputFormat)
        busy = true; error = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try PropertyListWorker.convert(snapshot) }.value
                outputXML = result.xml; outputJSON = result.json; metadata = result.metadata
                if formatInput, input == snapshot.text, inputFormat == snapshot.format { input = result.input }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func open() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "选择 XML / Binary plist 或 JSON 文件（最大 8 MB）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; error = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try PropertyListWorker.open(url) }.value
                input = result.input; inputFormat = result.inputFormat
                outputXML = result.xml; outputJSON = result.json; metadata = result.metadata
                if let preferred = result.preferredOutput { outputTab = preferred }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func export(_ format: String) {
        guard !busy else { return }
        let snapshot = PropertyListInputSnapshot(text: input, format: inputFormat)
        busy = true; error = nil
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { try PropertyListWorker.export(snapshot, format: format) }.value
                try FileActions.save(data, name: format == "JSON" ? "property-list.json" : "property-list.plist", type: format == "JSON" ? .json : .propertyList)
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func example() {
        guard !busy else { return }
        inputFormat = "XML plist"
        input = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>name</key><string>MComTool</string>
            <key>enabled</key><true/>
            <key>ports</key><array><integer>502</integer><integer>1883</integer></array>
            <key>created</key><date>2026-01-01T00:00:00Z</date>
            <key>bytes</key><data>AQID/w==</data>
        </dict>
        </plist>
        """
        convert()
    }
}

struct PropertyListToolView: View {
    @ObservedObject var model: PropertyListToolModel
    var body: some View {
        BoundedToolWorkspace(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Picker("输入格式", selection: $model.inputFormat) { Text("XML plist").tag("XML plist"); Text("JSON").tag("JSON") }.frame(width: 220)
                            Button("导入文件", action: model.open)
                            Button("示例", action: model.example)
                            Spacer(minLength: 6)
                            Button("格式化") { model.convert(formatInput: true) }
                            Button("校验并转换") { model.convert() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        }.disabled(model.busy)
                        Text(PropertyListTools.jsonTypeNote).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
            }
        } workspace: {
            HSplitView {
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack { Text("输入").font(.headline); Spacer(); Text("\(model.input.utf8.count.formatted()) B").font(.caption).foregroundStyle(.secondary); Button { model.input = "" } label: { Image(systemName: "trash") }.disabled(model.busy).help("清空输入") }.padding(12)
                        Divider(); CodeEditor(text: $model.input, editable: !model.busy).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Picker("结果格式", selection: $model.outputTab) { Text("XML plist").tag("XML plist"); Text("JSON").tag("JSON") }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 190)
                            Spacer(minLength: 8)
                            CopyFeedbackButton(text: model.output, iconOnly: true)
                            Menu { Button("XML plist") { model.export("XML plist") }; Button("Binary plist") { model.export("Binary plist") }; Button("JSON") { model.export("JSON") } } label: { Image(systemName: "square.and.arrow.up") }.menuStyle(.borderlessButton).fixedSize().disabled(model.busy || model.input.isEmpty).help("转换当前输入并导出")
                        }.padding(12)
                        Divider()
                        CodeEditor(text: Binding(get: { model.output }, set: { _ in }), editable: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if model.busy { ProgressView().controlSize(.mini); Text("处理中…") }
                    else { Text(model.metadata.isEmpty ? "支持 XML / Binary plist 与 JSON 导入、校验和转换。" : model.metadata) }
                    Spacer()
                }.font(.caption)
                Text("Binary plist 导入以带类型 JSON 编辑，保留 Date 小数；JSON / Binary 导出保留日期精度，XML 导出的日期精度为秒。").font(.caption2)
            }.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SystemToolNotice: View {
    let text: String
    var isError = false
    var dismiss: (() -> Void)?
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "info.circle")
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss { Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain).help("关闭提示") }
        }.font(.caption).foregroundStyle(isError ? Color.red : Color.secondary).padding(12)
            .background((isError ? Color.red : Color.secondary).opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}
