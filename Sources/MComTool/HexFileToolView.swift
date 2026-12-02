import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

@MainActor
final class HexFileToolModel: ObservableObject {
    @Published private(set) var url: URL?
    @Published private(set) var size: UInt64 = 0
    @Published private(set) var page: FileHexPage?
    @Published private(set) var loading = false
    @Published private(set) var exporting = false
    @Published var rowsPerPage = 64
    @Published var jumpInput = "0x0"
    @Published var exportOffset = "0"
    @Published var exportLength = "1024"
    @Published var error: String?
    @Published var selectedOffset: UInt64?
    private var reader: FileHexReader?
    private var token = UUID()
    private var worker: Task<Void, Never>?
    var pageSize: Int { rowsPerPage * 16 }
    var offset: UInt64 { page?.offset ?? 0 }
    var pageNumber: UInt64 { offset / UInt64(pageSize) + 1 }
    var pageCount: UInt64 { size == 0 ? 1 : (size - 1) / UInt64(pageSize) + 1 }
    var hasPrevious: Bool { offset > 0 && !loading }
    var hasNext: Bool { offset < size && UInt64(pageSize) < size - offset && !loading }
    deinit { worker?.cancel() }

    func chooseFile() {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.prompt = "打开文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }; open(url)
    }
    func open(_ url: URL) {
        do {
            let reader = try FileHexReader(url: url)
            self.reader = reader; self.url = url; size = reader.size
            selectedOffset = nil; jumpInput = "0x0"; exportOffset = "0"; exportLength = String(min(size, 1024))
            page = nil; error = nil; loadPage(at: 0)
        } catch { self.error = "\(url.lastPathComponent)：\(error.localizedDescription)" }
    }
    func loadPage(at requestedOffset: UInt64) {
        guard let reader else { return }
        guard requestedOffset <= size else { error = FileToolsError.invalidRange.localizedDescription; return }
        let start = size == 0 ? 0 : min(requestedOffset, size - 1) / UInt64(pageSize) * UInt64(pageSize)
        let count = pageSize; let id = UUID(); token = id
        worker?.cancel(); loading = true; error = nil
        worker = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try reader.read(offset: start, count: count) } }.value
            guard let self, !Task.isCancelled, self.token == id else { return }
            switch result { case .success(let page): self.page = page; case .failure(let error): self.page = nil; self.error = error.localizedDescription }
            self.loading = false; self.worker = nil
        }
    }
    func previous() { guard hasPrevious else { return }; selectedOffset = nil; loadPage(at: offset >= UInt64(pageSize) ? offset - UInt64(pageSize) : 0) }
    func next() { guard hasNext else { return }; selectedOffset = nil; loadPage(at: offset + UInt64(pageSize)) }
    func jump() {
        do {
            let requested = try FileTools.offset(jumpInput)
            guard requested < size || (size == 0 && requested == 0) else { throw FileToolsError.invalidRange }
            selectedOffset = size == 0 ? nil : requested; loadPage(at: requested)
        } catch { self.error = error.localizedDescription }
    }
    func resizePage() { loadPage(at: offset) }
    func savePage() {
        guard let page else { return }
        do { try FileActions.save(Data(page.dump.utf8), name: "\(url?.lastPathComponent ?? "file")-\(page.offset).hex.txt") } catch { self.error = error.localizedDescription }
    }
    func exportRange() {
        guard let reader, !exporting else { return }
        do {
            let start = try FileTools.offset(exportOffset); let length = try FileTools.offset(exportLength)
            guard start <= size, length <= size - start, length <= UInt64(FileHexReader.maximumRead) else { throw FileToolsError.invalidRange }
            let panel = NSSavePanel(); panel.nameFieldStringValue = "\(url?.lastPathComponent ?? "file")-\(start)-\(length).bin"
            guard panel.runModal() == .OK, let target = panel.url else { return }
            guard target.resolvingSymlinksInPath().standardizedFileURL != reader.url.resolvingSymlinksInPath().standardizedFileURL else {
                throw ToolError.invalid("导出文件不能覆盖正在查看的源文件。")
            }
            exporting = true; error = nil
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { let data = try reader.read(offset: start, count: Int(length)).data; try data.write(to: target, options: .atomic) }
                }.value
                guard let self else { return }; self.exporting = false
                if case .failure(let error) = result { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct HexFileToolView: View {
    @ObservedObject var model: HexFileToolModel
    @State private var dropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        BoundedToolWorkspace(spacing: 14, minimumWorkspaceHeight: 210) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    HStack(spacing: 14) {
                        Button { model.chooseFile() } label: { Label("打开文件", systemImage: "folder") }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.url?.lastPathComponent ?? "只读 HEX 查看器").font(.headline).lineLimit(1)
                            Text(model.url?.path ?? "按页读取，支持大文件").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        if model.url != nil { Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: model.size), countStyle: .file)).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                HStack(spacing: 10) {
                    Text("偏移").font(.caption).foregroundStyle(.secondary)
                    TextField("十进制或 0x HEX", text: $model.jumpInput).textFieldStyle(.roundedBorder).font(.system(.callout, design: .monospaced)).frame(width: 140).onSubmit { model.jump() }
                    Button("跳转") { model.jump() }.disabled(model.url == nil)
                    Spacer(minLength: 8)
                    Picker("每页", selection: $model.rowsPerPage) { ForEach([16, 32, 64, 128], id: \.self) { Text("\($0) 行").tag($0) } }.frame(width: 138)
                }
                .onChange(of: model.rowsPerPage) { _ in model.resizePage() }
            }
        } workspace: {
            ZStack {
                Color(nsColor: .textBackgroundColor)
                if let page = model.page, !page.data.isEmpty {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            hexHeader
                            Divider().padding(.vertical, 6)
                            ForEach(page.rows) { row in
                                HStack(spacing: 16) {
                                    Text(row.address).foregroundStyle(.secondary).frame(width: 105, alignment: .leading).textSelection(.enabled)
                                    HStack(spacing: 4) {
                                        ForEach(0..<16, id: \.self) { index in
                                            let exists = index < row.bytes.count
                                            let selected = model.selectedOffset == row.offset + UInt64(index)
                                            Text(exists ? String(format: "%02X", row.bytes[index]) : "  ")
                                                .frame(width: 22)
                                                .foregroundStyle(selected ? Color.white : .primary)
                                                .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                                                .padding(.trailing, index == 7 ? 8 : 0)
                                                .onTapGesture { if exists { model.selectedOffset = row.offset + UInt64(index); model.jumpInput = String(format: "0x%llX", row.offset + UInt64(index)) } }
                                        }
                                    }
                                    Text(row.ascii).frame(width: 142, alignment: .leading).textSelection(.enabled)
                                }
                                .font(.system(size: 12, design: .monospaced))
                                .padding(.vertical, 4).padding(.horizontal, 6)
                                .background(rowContainsSelection(row) ? Color.accentColor.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }.padding(12)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: model.url == nil ? "doc.text.magnifyingglass" : "doc").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text(emptyTitle).font(.headline)
                        Text(emptyHint).font(.caption).foregroundStyle(.secondary)
                    }.allowsHitTesting(false)
                }
                if model.loading { ProgressView().padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropTarget ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: dropTarget ? 2 : 1))
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget) { providers in
                guard let provider = providers.first else { return false }
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let url = FileToolDrop.url(from: item) else { return }; Task { @MainActor in model.open(url) }
                }
                return true
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Button { model.previous() } label: { Image(systemName: "chevron.left") }.help("上一页").disabled(!model.hasPrevious)
                    Text("\(model.pageNumber) / \(model.pageCount) 页").font(.caption).monospacedDigit().frame(minWidth: 90)
                    Button { model.next() } label: { Image(systemName: "chevron.right") }.help("下一页").disabled(!model.hasNext)
                    Spacer(minLength: 4)
                    if let selected = model.selectedOffset { Text(String(format: "选中 0x%llX", selected)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary) }
                    CopyFeedbackButton(text: model.page?.hex ?? "", title: "复制 HEX")
                    Button("导出当前页") { model.savePage() }.disabled(model.page == nil || model.loading)
                }
                WorkspacePanel(padding: 12) {
                    HStack(spacing: 10) {
                        Text("导出原始字节").font(.callout.weight(.medium))
                        TextField("起始偏移", text: $model.exportOffset).textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced)).frame(width: 110).help("起始偏移：十进制或 0x HEX")
                        TextField("长度", text: $model.exportLength).textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced)).frame(width: 100).help("字节数量：十进制或 0x HEX")
                        Text("≤ 1 MiB").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if model.exporting { ProgressView().controlSize(.small) }
                        Button("导出范围") { model.exportRange() }.disabled(model.url == nil || model.exporting)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dropTarget)
    }
    private var hexHeader: some View {
        HStack(spacing: 16) {
            Text("偏移 / HEX").frame(width: 105, alignment: .leading)
            HStack(spacing: 4) { ForEach(0..<16, id: \.self) { index in Text(String(format: "%02X", index)).frame(width: 22).padding(.trailing, index == 7 ? 8 : 0) } }
            Text("ASCII").frame(width: 142, alignment: .leading)
        }.font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.secondary).padding(.horizontal, 6)
    }
    private func rowContainsSelection(_ row: FileHexRow) -> Bool {
        guard let selected = model.selectedOffset else { return false }; return selected >= row.offset && selected - row.offset < UInt64(row.bytes.count)
    }
    private var emptyTitle: String {
        if model.url == nil { return "拖入一个文件开始查看" }
        if model.loading { return "正在读取文件" }
        if model.error != nil { return "无法读取文件" }
        return model.size == 0 ? "空文件 · 0 字节" : "没有可显示的数据"
    }
    private var emptyHint: String {
        if model.url == nil { return "地址、十六进制、ASCII 并排显示" }
        if model.error != nil { return "请重新打开文件后再试" }
        return "按页读取，文件内容保持只读"
    }
}
