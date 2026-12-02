import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

private struct ObjectGenerationSnapshot: Sendable {
    let input: String
    let format: String
    let language: ObjectCodeLanguage
    let rootName: String
}

@MainActor
final class ObjectGeneratorToolModel: ObservableObject {
    @Published var input = ""
    @Published var sourceFormat: DocumentFormat = .json
    @Published var language: ObjectCodeLanguage = .swift
    @Published var rootName = "Root"
    @Published var output = ""
    @Published var notes: [String] = []
    @Published var busy = false
    @Published var error: String?
    @Published private(set) var generatedName = "Root"
    @Published private(set) var generatedExtension = "swift"
    @Published private(set) var metadata = ""
    private var generatedSnapshot: ObjectGenerationSnapshot?
    var stale: Bool {
        guard let generatedSnapshot, !output.isEmpty else { return false }
        return generatedSnapshot.input != input || generatedSnapshot.format != sourceFormat.rawValue || generatedSnapshot.language != language || generatedSnapshot.rootName != rootName
    }

    func generate() {
        guard !busy else { return }
        let snapshot = ObjectGenerationSnapshot(input: input, format: sourceFormat.rawValue, language: language, rootName: rootName)
        busy = true; error = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ObjectCodeGenerator.generate(snapshot.input, from: DocumentFormat(rawValue: snapshot.format) ?? .json, language: snapshot.language, rootName: snapshot.rootName)
                }.value
                output = result.code; notes = result.notes; generatedName = result.rootName; generatedExtension = result.fileExtension
                generatedSnapshot = snapshot
                metadata = "\(result.typeCount) 个对象类型 · \(result.code.utf8.count.formatted()) B · \(snapshot.language.rawValue)"
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    func open() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json, .xml, UTType(filenameExtension: "toml") ?? .plainText, .plainText]
        panel.message = "导入 UTF-8 JSON / XML / TOML 样本（最大 1 MiB）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; error = nil
        Task {
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= ObjectCodeGenerator.inputLimit else { throw ToolError.invalid("导入文件超过 1 MiB 上限") }
                    let data = try Data(contentsOf: url)
                    guard data.count <= ObjectCodeGenerator.inputLimit else { throw ToolError.invalid("导入文件超过 1 MiB 上限") }
                    guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("请使用 UTF-8 编码的样本文件") }
                    return text
                }.value
                input = text
                switch url.pathExtension.lowercased() { case "xml": sourceFormat = .xml; case "toml": sourceFormat = .toml; default: sourceFormat = .json }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    func example() {
        guard !busy else { return }
        sourceFormat = .json; rootName = "DeviceResponse"
        input = """
        {
          "request-id": "req-001",
          "online": true,
          "devices": [
            { "id": 1, "name": "Sensor", "temperature": 23.5, "location": { "room": "Lab" } },
            { "id": 2, "name": "Relay", "location": null }
          ]
        }
        """
        generate()
    }

    func save() {
        guard !output.isEmpty else { return }
        do { try FileActions.save(Data(output.utf8), name: generatedName + "." + generatedExtension, type: UTType(filenameExtension: generatedExtension) ?? .plainText) }
        catch { self.error = error.localizedDescription }
    }
}

struct ObjectGeneratorToolView: View {
    @ObservedObject var model: ObjectGeneratorToolModel
    var body: some View {
        BoundedToolWorkspace(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 16) {
                            Picker("输入格式", selection: $model.sourceFormat) { ForEach(DocumentFormat.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 160)
                            Picker("开发语言", selection: $model.language) { ForEach(ObjectCodeLanguage.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 270)
                            HStack(spacing: 8) { Text("根类型"); TextField("根类型名称", text: $model.rootName).textFieldStyle(.roundedBorder) }.frame(minWidth: 160, maxWidth: 240)
                            Spacer(minLength: 0)
                        }.disabled(model.busy)
                        HStack(spacing: 12) {
                            Button("导入文件", action: model.open)
                            Button("示例", action: model.example)
                            Text("输入对象或数组，自动推断嵌套类型与可选字段。名称变更会保留原始键映射。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if model.busy { ProgressView().controlSize(.small) }
                            Button("生成对象类", action: model.generate).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        }.disabled(model.busy)
                    }
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
                if model.stale { SystemToolNotice(text: "输入或生成选项已更改，当前结果来自上一次生成；点击“生成对象类”更新。") }
            }
        } workspace: {
            HSplitView {
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack { Text("输入样本").font(.headline); Spacer(); Text("\(model.input.utf8.count.formatted()) B / 1 MiB").font(.caption).foregroundStyle(.secondary); Button { model.input = "" } label: { Image(systemName: "trash") }.disabled(model.busy).help("清空输入") }.padding(12)
                        Divider(); CodeEditor(text: $model.input, editable: !model.busy).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("生成代码").font(.headline)
                            Spacer(minLength: 8)
                            CopyFeedbackButton(text: model.output, iconOnly: true)
                            Button(action: model.save) { Image(systemName: "square.and.arrow.up") }.disabled(model.output.isEmpty || model.busy).help("保存生成代码")
                        }.padding(12)
                        Divider(); CodeEditor(text: Binding(get: { model.output }, set: { _ in }), editable: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if !model.notes.isEmpty {
                    ViewThatFits(in: .vertical) {
                        generationNotes
                        ScrollView { generationNotes }
                    }.frame(maxHeight: 116)
                }
                Text(model.metadata.isEmpty ? "支持 Swift、TypeScript、Kotlin、Java、C#、Go 与 Python；所有生成在本机完成。" : model.metadata).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var generationNotes: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(model.notes.enumerated()), id: \.offset) { _, note in
                Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
