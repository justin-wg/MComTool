import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

@MainActor
private final class DocumentConvertOwner {
    weak var model: DocumentConvertToolModel?
    init(_ model: DocumentConvertToolModel) { self.model = model }
}

@MainActor
final class DocumentConvertToolModel: ObservableObject {
    @Published var operation: DocumentConversionOperation = .document {
        didSet { if operation != .imagesPDF, files.count > 1 { files = Array(files.prefix(1)); selectedSource = files.first } }
    }
    @Published var outputFormat: DocumentExportFormat = .pdf
    @Published var imageFormat: ImageExportFormat = .png
    @Published var pageRange = ""
    @Published var maximumDimension = "1920"
    @Published private(set) var files: [URL] = []
    @Published private(set) var result: DocumentConversionResult?
    @Published var selectedResult: UUID?
    @Published var selectedSource: URL?
    @Published private(set) var running = false
    @Published private(set) var progress = 0.0
    @Published var error: String?
    @Published var notice: String?
    private var worker: Task<Void, Never>?
    private var request = UUID()
    deinit { worker?.cancel() }
    var selectedOutput: ConvertedDocumentFile? { result?.files.first { $0.id == selectedResult } }
    var canMoveUp: Bool { guard let selectedSource, let index = files.firstIndex(of: selectedSource) else { return false }; return index > 0 }
    var canMoveDown: Bool { guard let selectedSource, let index = files.firstIndex(of: selectedSource) else { return false }; return index + 1 < files.count }

    func chooseFiles() {
        guard !running else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = operation == .imagesPDF
        switch operation {
        case .pdfImages, .pdfText: panel.allowedContentTypes = [.pdf]
        case .imagesPDF: panel.allowedContentTypes = [.image]
        case .document: panel.allowedContentTypes = [.plainText, .rtf, .html, UTType("com.microsoft.word.doc") ?? .data, UTType("org.openxmlformats.wordprocessingml.document") ?? .data]
        }
        guard panel.runModal() == .OK else { return }; addFiles(panel.urls)
    }

    func addFiles(_ urls: [URL]) {
        guard !running else { return }
        error = nil; notice = nil
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty else { error = "请添加本地文件"; return }
        if operation == .imagesPDF {
            for url in local where !files.contains(url) {
                guard files.count < DocumentConversionTools.maximumPages else { error = "最多添加 200 个文件"; break }; files.append(url)
            }
        } else { files = [local[0]]; if local.count > 1 { notice = "此模式一次处理一个文件，已选择第一个文件" } }
        selectedSource = files.last
    }

    func removeSource() { guard !running else { return }; files.removeAll { $0 == selectedSource }; selectedSource = files.first }
    func clearFiles() { guard !running else { return }; files.removeAll(); selectedSource = nil }
    func moveSource(_ direction: Int) {
        guard !running, let selectedSource, let index = files.firstIndex(of: selectedSource), files.indices.contains(index + direction) else { return }
        files.swapAt(index, index + direction)
    }
    func clearResult() { guard !running else { return }; result = nil; selectedResult = nil; notice = nil }
    func cancel() { worker?.cancel() }

    func convert() {
        guard !running, !files.isEmpty else { return }
        let dimension: Int
        if operation == .pdfImages || operation == .imagesPDF {
            guard let parsed = Int(maximumDimension), (1...8192).contains(parsed) else { error = "最长边必须为 1…8192 像素"; return }; dimension = parsed
        } else { dimension = 1920 }
        var options = DocumentConversionOptions(operation: operation)
        options.outputFormat = outputFormat; options.imageFormat = imageFormat; options.pageRange = pageRange; options.maximumDimension = dimension
        let input = files, identifier = UUID(), owner = DocumentConvertOwner(self)
        request = identifier; running = true; progress = 0; error = nil; notice = nil
        worker = Task.detached(priority: .userInitiated) {
            do {
                let converted = try DocumentConversionTools.convert(files: input, options: options, shouldCancel: { Task.isCancelled }) { done, total in
                    let fraction = total > 0 ? Double(done) / Double(total) : 0
                    Task { @MainActor in
                        guard let model = owner.model, model.request == identifier, model.running else { return }; model.progress = fraction
                    }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    guard let model = owner.model, model.request == identifier else { return }
                    model.result = converted; model.selectedResult = converted.files.first?.id; model.notice = converted.summary
                }
            } catch {
                let cancelled = error is CancellationError, message = error.localizedDescription
                await MainActor.run {
                    guard let model = owner.model, model.request == identifier else { return }
                    if cancelled { model.notice = "已取消；上一次生成的结果仍保留" } else { model.error = message }
                }
            }
            await MainActor.run {
                guard let model = owner.model, model.request == identifier else { return }; model.running = false; model.worker = nil
            }
        }
    }

    func saveSelected() {
        guard !running, let output = selectedOutput else { return }
        do { try FileActions.save(output.data, name: output.name, type: UTType(output.typeIdentifier) ?? .data) }
        catch { self.error = error.localizedDescription }
    }

    func saveAll() {
        guard !running, let outputs = result?.files, !outputs.isEmpty else { return }
        if outputs.count == 1 { selectedResult = outputs[0].id; saveSelected(); return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false; panel.prompt = "选择导出目录"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let identifier = UUID(), owner = DocumentConvertOwner(self)
        request = identifier; running = true; progress = 0; error = nil; notice = nil
        worker = Task.detached(priority: .userInitiated) {
            let access = directory.startAccessingSecurityScopedResource(); defer { if access { directory.stopAccessingSecurityScopedResource() } }
            var written = 0
            do {
                for output in outputs {
                    guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent(output.name).path) else { throw ToolError.invalid("目标文件已存在：\(output.name)。请选择空目录；不会覆盖文件") }
                }
                for output in outputs {
                    try Task.checkCancellation()
                    try output.data.write(to: directory.appendingPathComponent(output.name), options: .withoutOverwriting)
                    written += 1; let fraction = Double(written) / Double(outputs.count)
                    await MainActor.run { guard let model = owner.model, model.request == identifier else { return }; model.progress = fraction }
                }
                let count = written
                await MainActor.run { guard let model = owner.model, model.request == identifier else { return }; model.notice = "已导出 \(count) 个文件" }
            } catch {
                let cancelled = error is CancellationError, message = error.localizedDescription, count = written
                await MainActor.run {
                    guard let model = owner.model, model.request == identifier else { return }
                    if cancelled { model.notice = "已取消导出；已写入 \(count) 个文件，保留已完成文件" }
                    else { model.error = "导出失败（已写入 \(count) 个文件）：\(message)" }
                }
            }
            await MainActor.run { guard let model = owner.model, model.request == identifier else { return }; model.running = false; model.worker = nil }
        }
    }
}

struct DocumentConvertToolView: View {
    @ObservedObject var model: DocumentConvertToolModel
    @State private var dropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BoundedToolWorkspace(minimumWorkspaceHeight: 340) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Picker("转换操作", selection: $model.operation) { ForEach(DocumentConversionOperation.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 245).disabled(model.running)
                            Button { model.chooseFiles() } label: { Label(model.operation == .imagesPDF ? "添加图片" : "选择文件", systemImage: "folder") }.disabled(model.running)
                            Spacer()
                            if model.running { ProgressView().controlSize(.small); Button("取消", action: model.cancel) }
                            else { Button("生成结果", action: model.convert).buttonStyle(.borderedProminent).disabled(model.files.isEmpty) }
                        }
                        Text(model.operation.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        options.disabled(model.running)
                        if model.running { ProgressView(value: model.progress).progressViewStyle(.linear) }
                    }
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if let notice = model.notice { Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        } workspace: {
            HSplitView {
                sourcePanel.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                resultPanel.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            ViewThatFits(in: .horizontal) {
                HStack { footerHelp; Spacer(minLength: 8); saveActions }
                VStack(alignment: .leading, spacing: 10) { footerHelp; saveActions }
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget) { providers in
            guard !model.running else { return false }
            // Resolve in provider order so multi-image PDF page order follows the drop order.
            Task {
                var urls: [URL] = []
                for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    let url: URL? = await withCheckedContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in continuation.resume(returning: FileToolDrop.url(from: item)) }
                    }
                    if let url { urls.append(url) }
                }
                model.addFiles(urls)
            }
            return true
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(dropTarget ? Color.accentColor : .clear, lineWidth: 2))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dropTarget)
    }

    @ViewBuilder private var options: some View {
        HStack(spacing: 14) {
            if model.operation == .document {
                Picker("输出格式", selection: $model.outputFormat) { ForEach(DocumentExportFormat.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 180)
            }
            if model.operation == .pdfImages {
                Picker("输出格式", selection: $model.imageFormat) { Text("PNG").tag(ImageExportFormat.png); Text("JPEG").tag(ImageExportFormat.jpeg) }.frame(width: 165)
            }
            if model.operation == .pdfImages || model.operation == .pdfText {
                TextField("全部页面；例 1-3,5", text: $model.pageRange).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            if model.operation == .pdfImages || model.operation == .imagesPDF {
                HStack(spacing: 6) { Text("最长边"); TextField("1920", text: $model.maximumDimension).textFieldStyle(.roundedBorder).frame(width: 72); Text("px").foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
    }

    private var sourcePanel: some View {
        WorkspacePanel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("输入文件 · \(model.files.count)").font(.headline); Spacer(); Button("清空", action: model.clearFiles).disabled(model.running || model.files.isEmpty) }
                List(selection: $model.selectedSource) {
                    ForEach(Array(model.files.enumerated()), id: \.element) { index, url in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(index + 1). \(url.lastPathComponent)").font(.callout).lineLimit(1)
                            Text(url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }.padding(.vertical, 4).tag(url)
                    }
                }.listStyle(.inset).frame(maxWidth: .infinity, maxHeight: .infinity).overlay {
                    if model.files.isEmpty { VStack(spacing: 10) { Image(systemName: "doc.badge.arrow.up").font(.system(size: 32)); Text("选择文件或拖入文件").font(.callout) }.foregroundStyle(.secondary).allowsHitTesting(false) }
                }
                HStack {
                    Button("移除选中", action: model.removeSource).disabled(model.running || model.selectedSource == nil)
                    if model.operation == .imagesPDF {
                        Button("上移") { model.moveSource(-1) }.disabled(model.running || !model.canMoveUp)
                        Button("下移") { model.moveSource(1) }.disabled(model.running || !model.canMoveDown)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var resultPanel: some View {
        WorkspacePanel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("最近生成结果").font(.headline); Spacer(); Button("清除", action: model.clearResult).disabled(model.running || model.result == nil) }
                if let result = model.result {
                    Text("\(result.files.count) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(result.byteCount), countStyle: .file))").font(.caption).foregroundStyle(.secondary)
                    List(selection: $model.selectedResult) {
                        ForEach(result.files) { file in
                            HStack { Text(file.name).lineLimit(1); Spacer(); Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file)).foregroundStyle(.secondary) }.font(.callout).tag(file.id)
                        }
                    }.listStyle(.inset).frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
                    if let text = result.textPreview {
                        Text("文本预览（最多前 20,000 字符）").font(.caption).foregroundStyle(.secondary)
                        CodeEditor(text: .constant(text), editable: false).frame(minHeight: 100, maxHeight: .infinity)
                    }
                } else {
                    VStack(spacing: 12) { Image(systemName: "doc.richtext").font(.system(size: 36)); Text("转换后可查看清单并保存结果").font(.callout) }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var footerHelp: some View {
        Text("本地离线转换 · 单个输入 ≤50 MB · 总输出 ≤128 MB · 结果保留至清除或下次成功生成")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private var saveActions: some View {
        HStack {
            Button("保存选中", action: model.saveSelected).disabled(model.running || model.selectedOutput == nil)
            Button("保存全部", action: model.saveAll).disabled(model.running || model.result == nil)
        }
    }
}
