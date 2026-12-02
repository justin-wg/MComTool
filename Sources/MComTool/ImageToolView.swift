import SwiftUI
import UniformTypeIdentifiers
import MComCore

@MainActor
final class ImageToolModel: ObservableObject {
    @Published var information: ImageInformation?
    @Published var preview: NSImage?
    @Published var convertedPreview: NSImage?
    @Published var convertedInformation: ImageInformation?
    @Published var filename = ""
    @Published var exportFormat: ImageExportFormat = .png { didSet { invalidateResult() } }
    @Published var maximumDimension = "1920" { didSet { invalidateResult() } }
    @Published var quality = 0.9 { didSet { invalidateResult() } }
    @Published var removeMetadata = true { didSet { invalidateResult() } }
    @Published var showConverted = false
    @Published var includeDataURI = true
    @Published var base64Source = "原图"
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    private var original: Data?
    private var converted: Data?
    private var job = UUID()
    var hasConverted: Bool { converted != nil }
    var metadata: String { (showConverted ? convertedInformation : information)?.metadata ?? "" }
    var activePreview: NSImage? { showConverted ? convertedPreview : preview }
    var base64Available: Bool { base64Source == "原图" ? original != nil : converted != nil }

    func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }; load(url)
    }

    func load(_ url: URL) {
        guard !busy else { return }; let identifier = UUID(); job = identifier; busy = true; error = nil; notice = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try MediaFileDrop.read(url)
                    return (data, try ImageTools.inspect(data), try ImageTools.thumbnail(data))
                }.value
                guard job == identifier else { return }
                original = result.0; information = result.1; preview = NSImage(cgImage: result.2, size: .zero); filename = url.lastPathComponent
                invalidateResult(); base64Source = "原图"
                if result.1.frameCount > 1 { notice = "包含 \(result.1.frameCount) 帧，预览和导出使用第一帧" }
            } catch { if job == identifier { self.error = error.localizedDescription } }
            if job == identifier { busy = false }
        }
    }

    func convert() {
        guard !busy, let original else { return }
        guard let maximum = Int(maximumDimension), (1...8192).contains(maximum) else { error = "最长边必须为 1…8192 像素"; return }
        let format = exportFormat, quality = quality, remove = removeMetadata, identifier = UUID(); job = identifier; busy = true; error = nil; notice = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try ImageTools.convert(original, format: format, maximumDimension: maximum, quality: quality, removeMetadata: remove)
                    return (data, try ImageTools.inspect(data), try ImageTools.thumbnail(data))
                }.value
                guard job == identifier else { return }
                converted = result.0; convertedInformation = result.1; convertedPreview = NSImage(cgImage: result.2, size: .zero); showConverted = true
                notice = "已生成 \(result.1.width) × \(result.1.height) · \(ByteCountFormatter.string(fromByteCount: Int64(result.0.count), countStyle: .file))"
            } catch { if job == identifier { self.error = error.localizedDescription } }
            if job == identifier { busy = false }
        }
    }

    func saveConverted() {
        guard let converted else { return }
        let name = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        do { try FileActions.save(converted, name: "\(name)-converted.\(exportFormat.fileExtension)", type: UTType(exportFormat.typeIdentifier) ?? .data) } catch { self.error = error.localizedDescription }
    }

    func base64(save: Bool) {
        guard !busy else { return }
        let data = base64Source == "原图" ? original : converted
        let mimeType = base64Source == "原图" ? information?.mimeType : convertedInformation?.mimeType
        guard let data else { return }
        guard data.count <= 10 * 1024 * 1024 else { error = "Base64 仅支持 10 MB 以内的图片，请先缩小图片"; return }
        busy = true; error = nil; notice = nil; let includeURI = includeDataURI
        Task {
            let text = await Task.detached(priority: .userInitiated) { (includeURI ? "data:\(mimeType ?? "application/octet-stream");base64," : "") + data.base64EncodedString() }.value
            do {
                if save { try FileActions.save(Data(text.utf8), name: "image-base64.txt") }
                else { FileActions.copy(text); notice = "Base64 已复制到剪贴板" }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    private func invalidateResult() { converted = nil; convertedInformation = nil; convertedPreview = nil; showConverted = false }
}

// Shared by the image and QR views. File reads happen on a worker, not the main actor.
enum MediaFileDrop {
    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ToolError.invalid("请拖入本地图片文件") }
        let accessed = url.startAccessingSecurityScopedResource(); defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw ToolError.invalid("请选择图片文件，不能导入文件夹") }
        guard (values.fileSize ?? 0) <= ImageTools.maximumFileBytes else { throw ToolError.invalid("图片超过 50 MB 上限") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= ImageTools.maximumFileBytes else { throw ToolError.invalid("图片超过 50 MB 上限") }; return data
    }
    @MainActor static func accept(_ providers: [NSItemProvider], receive: @escaping @MainActor (URL) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let value = item as? URL { url = value }
            else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else { url = nil }
            if let url { Task { @MainActor in receive(url) } }
        }
        return true
    }
}

struct ImageToolView: View {
    @ObservedObject var model: ImageToolModel
    @State private var dropTargeted = false
    @State private var detailsTab = "基本信息"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        BoundedToolWorkspace(minimumWorkspaceHeight: 250) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    HStack(spacing: 14) {
                        Button { model.chooseFile() } label: { Label("选择图片", systemImage: "folder") }.disabled(model.busy)
                        Text(model.filename.isEmpty ? "选择图片或拖入文件以开始处理" : model.filename).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if model.busy { ProgressView().controlSize(.small) }
                    }
                }
                if let error = model.error { message(error, color: .red, icon: "exclamationmark.circle") }
                if let notice = model.notice { message(notice, color: .secondary, icon: "checkmark.circle") }
            }
        } workspace: {
            HSplitView {
                previewPanel.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                detailsPanel.frame(minWidth: 270, idealWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { exportControls; Spacer(minLength: 8); exportActions }
                            VStack(alignment: .leading, spacing: 12) { exportControls; exportActions }
                        }
                        if model.exportFormat.supportsQuality {
                            HStack { Text("压缩质量").font(.caption).foregroundStyle(.secondary); Slider(value: $model.quality, in: 0.1...1).frame(maxWidth: 220); Text("\(Int(model.quality * 100))%").font(.caption.monospacedDigit()).frame(width: 36) }
                        }
                        Text(model.exportFormat.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack { metadataControl; Spacer(); metadataHint }
                            VStack(alignment: .leading, spacing: 8) { metadataControl; metadataHint }
                        }
                    }.disabled(model.busy)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { base64Controls; Spacer(minLength: 10); base64Actions }
                    VStack(alignment: .leading, spacing: 10) { base64Controls; base64Actions }
                }.disabled(model.busy)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.error != nil)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted) { providers in !model.busy && MediaFileDrop.accept(providers) { model.load($0) } }
    }
    private var previewPanel: some View {
        WorkspacePanel(padding: 12) {
            VStack(spacing: 10) {
                HStack { Text("预览").font(.headline); Spacer(); if model.hasConverted { Picker("预览来源", selection: $model.showConverted) { Text("原图").tag(false); Text("导出结果").tag(true) }.pickerStyle(.segmented).frame(width: 180) } }
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor))
                    .overlay {
                        if let image = model.activePreview {
                            GeometryReader { viewport in
                                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                                    .frame(width: max(0, viewport.size.width - 20), height: max(0, viewport.size.height - 20))
                                    .padding(10)
                            }
                        } else {
                            VStack(spacing: 12) { Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36)).foregroundStyle(.secondary); Text("选择图片或将图片文件拖到这里").font(.callout).foregroundStyle(.secondary); Text("最多 50 MB · PNG / JPEG / HEIC / GIF 等").font(.caption).foregroundStyle(.tertiary) }.padding()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropTargeted ? Color.accentColor : .clear, lineWidth: 2))
                if !model.filename.isEmpty { Text(model.filename).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var detailsPanel: some View {
        WorkspacePanel(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("图片信息", selection: $detailsTab) { Text("基本信息").tag("基本信息"); Text("元数据").tag("元数据") }.pickerStyle(.segmented)
                if detailsTab == "元数据" {
                    HStack { Text(model.showConverted ? "导出结果元数据" : "原图元数据").font(.caption).foregroundStyle(.secondary); Spacer(); CopyFeedbackButton(text: model.metadata, title: "复制元数据", iconOnly: true) }
                    CodeEditor(text: Binding(get: { model.metadata }, set: { _ in }), editable: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let info = model.information { information(info, title: "原图") }
                            if let info = model.convertedInformation { Divider(); information(info, title: "导出结果") }
                            if model.information == nil { Text("加载图片后显示格式、尺寸、大小和元数据。").font(.callout).foregroundStyle(.secondary).padding(.vertical, 14) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    private func information(_ value: ImageInformation, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            detail("格式", value.format)
            detail("像素尺寸", "\(value.width) × \(value.height)")
            detail("文件大小", ByteCountFormatter.string(fromByteCount: Int64(value.byteCount), countStyle: .file))
            detail("帧数", String(value.frameCount))
            Text(value.typeIdentifier).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
    private func detail(_ title: String, _ value: String) -> some View { HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).textSelection(.enabled) }.font(.callout) }
    private var exportControls: some View {
        HStack(spacing: 12) {
            Picker("输出格式", selection: $model.exportFormat) { ForEach(ImageExportFormat.allCases.filter(\.available), id: \.self) { Text($0.rawValue).tag($0) } }.frame(width: 155)
            HStack(spacing: 6) { Text("最长边"); TextField("1920", text: $model.maximumDimension).textFieldStyle(.roundedBorder).frame(width: 72); Text("px").foregroundStyle(.secondary) }.fixedSize()
        }
    }
    private var exportActions: some View { HStack { Button("生成结果") { model.convert() }.buttonStyle(.borderedProminent).disabled(model.information == nil); Button { model.saveConverted() } label: { Label("保存图片", systemImage: "square.and.arrow.down") }.disabled(!model.hasConverted) } }
    private var base64Controls: some View { HStack(spacing: 12) { Picker("Base64", selection: $model.base64Source) { Text("原图").tag("原图"); Text("导出结果").tag("导出结果") }.frame(width: 168); Toggle("Data URI 前缀", isOn: $model.includeDataURI).fixedSize() } }
    private var base64Actions: some View { HStack { Button("复制 Base64") { model.base64(save: false) }; Button("导出 Base64") { model.base64(save: true) } }.disabled(!model.base64Available) }
    private var metadataControl: some View { Toggle("清除 EXIF / GPS 等拍摄信息", isOn: $model.removeMetadata).disabled(!model.exportFormat.supportsMetadata) }
    private var metadataHint: some View { Text("保留色彩信息 · 不放大原图").font(.caption).foregroundStyle(.secondary) }
    private func message(_ text: String, color: Color, icon: String) -> some View { Label(text, systemImage: icon).font(.caption).foregroundStyle(color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).transition(.opacity) }
}
