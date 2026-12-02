import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

private struct BatchFileSource: Identifiable { let id = UUID(); var url: URL }
struct BatchFileDisplayRow: Identifiable {
    let id: UUID
    let source: URL
    let destination: URL?
    let previewStatus: BatchFilePreviewStatus?
}
@MainActor
private final class BatchFileWeakOwner {
    weak var value: BatchFileToolModel?
    init(_ value: BatchFileToolModel) { self.value = value }
}

@MainActor
final class BatchFileToolModel: ObservableObject {
    @Published var action: BatchFileAction = .rename { didSet { if action != oldValue { invalidate() } } }
    @Published var naming = BatchFileNaming() { didSet { if naming != oldValue { invalidate() } } }
    @Published var sequenceStart = "1" { didSet { if sequenceStart != oldValue { invalidate() } } }
    @Published private(set) var directory: URL? { didSet { if directory != oldValue { invalidate() } } }
    @Published private var files: [BatchFileSource] = []
    @Published private(set) var plan: BatchFilePlan?
    @Published private(set) var results: [UUID: BatchFileResult] = [:]
    @Published private(set) var current: BatchFileProgress?
    @Published private(set) var running = false
    @Published private(set) var previewing = false
    @Published private(set) var lastManifest = ""
    @Published var selectedID: UUID?
    @Published var error: String?
    @Published var notice: String?
    private var worker: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var runID = UUID()
    private var previewID = UUID()
    deinit { worker?.cancel(); previewTask?.cancel() }

    var rows: [BatchFileDisplayRow] {
        if let plan { return plan.entries.map { BatchFileDisplayRow(id: $0.id, source: $0.source, destination: $0.destination, previewStatus: $0.status) } }
        return files.map { BatchFileDisplayRow(id: $0.id, source: $0.url, destination: nil, previewStatus: nil) }
    }
    var selected: BatchFileDisplayRow? { rows.first { $0.id == selectedID } }
    var busy: Bool { running || previewing }
    var canExecute: Bool { !busy && plan?.blockedCount == 0 && (plan?.readyCount ?? 0) > 0 && results.isEmpty }
    var totalFraction: Double {
        let portion = current.flatMap { results[$0.id] == nil && $0.totalBytes > 0 ? Double($0.completedBytes) / Double($0.totalBytes) : nil } ?? 0
        return min(1, (Double(results.count) + portion) / Double(max(1, rows.count)))
    }
    func chooseFiles() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true; panel.prompt = "添加文件"
        guard panel.runModal() == .OK else { return }; addFiles(panel.urls)
    }
    func addFiles(_ urls: [URL]) {
        guard !busy else { return }; invalidate(); error = nil
        var known = Set(files.map { $0.url.standardizedFileURL.path })
        var additions: [BatchFileSource] = []
        for url in urls {
            let normalized = url.standardizedFileURL
            guard url.isFileURL, known.insert(normalized.path).inserted else { continue }
            guard files.count + additions.count < 10_000 else { error = "每批最多处理 10,000 个文件。"; break }
            // File-system validation is performed by the background preview.
            additions.append(BatchFileSource(url: normalized))
        }
        files.append(contentsOf: additions)
    }
    func chooseDirectory() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false; panel.canCreateDirectories = true; panel.prompt = "选择目标目录"
        guard panel.runModal() == .OK else { return }; directory = panel.url
    }
    func sortFiles() { guard !busy else { return }; files.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }; invalidate() }
    func removeSelected() {
        guard !busy, let row = selected else { return }
        let result = results[row.id]
        let currentURL = result?.status == .completed && action != .copy ? result?.destination ?? row.source : row.source
        files.removeAll { $0.url == currentURL }; invalidate()
    }
    func clear() { guard !busy else { return }; files.removeAll(); invalidate(); error = nil }
    private func invalidate() {
        guard !running else { return }
        previewTask?.cancel(); previewTask = nil; previewID = UUID(); previewing = false; runID = UUID()
        plan = nil; results = [:]; current = nil; selectedID = nil; notice = nil; error = nil
    }
    func preview() {
        guard !busy else { return }; error = nil; notice = nil; results = [:]; current = nil; selectedID = nil
        do {
            var rules = naming
            if rules.numbered {
                guard let start = UInt64(sequenceStart.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw BatchFileError.invalid("起始序号应为非负整数。") }
                rules.sequenceStart = start
            }
            let rulesSnapshot = rules
            let urls = files.map(\.url), action = action, directory = directory, token = UUID(); previewID = token
            previewing = true; plan = nil
            previewTask = Task { [weak self] in
                let background = Task.detached(priority: .userInitiated) { Result { try BatchFileTools.preview(files: urls, action: action, naming: rulesSnapshot, directory: directory, shouldCancel: { Task.isCancelled }) } }
                let result = await withTaskCancellationHandler(operation: { await background.value }, onCancel: { background.cancel() })
                guard let self, !Task.isCancelled, self.previewID == token else { return }
                switch result { case .success(let plan): self.plan = plan; self.selectedID = plan.entries.first?.id; case .failure(let error): self.error = error.localizedDescription }
                self.previewing = false; self.previewTask = nil
            }
        } catch { plan = nil; self.error = error.localizedDescription }
    }
    func execute() {
        guard canExecute, let plan else { return }
        running = true; error = nil; notice = nil; current = nil; let token = UUID(); runID = token
        let owner = BatchFileWeakOwner(self)
        worker = Task.detached(priority: .userInitiated) {
            do {
                var lastUpdate = Date.distantPast
                let outcomes = try BatchFileTools.execute(plan, shouldCancel: { Task.isCancelled }, progress: { update in
                    let now = Date()
                    guard update.completedBytes == 0 || update.completedBytes == update.totalBytes || now.timeIntervalSince(lastUpdate) >= 0.08 else { return }
                    lastUpdate = now
                    Task { @MainActor in guard let model = owner.value, model.runID == token else { return }; model.current = update }
                }, completed: { result in
                    Task { @MainActor in guard let model = owner.value, model.runID == token else { return }; model.results[result.id] = result }
                })
                let manifest = BatchFileTools.manifest(action: plan.action, results: outcomes)
                await MainActor.run {
                    guard let model = owner.value, model.runID == token else { return }
                    model.results = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.id, $0) }); model.lastManifest = manifest
                    if plan.action != .copy {
                        for result in outcomes where result.status == .completed {
                            if let target = result.destination, let index = model.files.firstIndex(where: { $0.url == result.source }) { model.files[index].url = target }
                        }
                    }
                    let successful = outcomes.filter { $0.status == .completed }.count
                    let failed = outcomes.filter { $0.status == .failed || $0.status == .copiedOnly }.count
                    let cancelled = outcomes.filter { $0.status == .cancelled }.count
                    model.notice = "完成 \(successful) 个 · 失败/未完成 \(failed) 个 · 取消 \(cancelled) 个"
                    model.running = false; model.worker = nil; model.current = nil; model.runID = UUID()
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { guard let model = owner.value, model.runID == token else { return }; model.error = message; model.running = false; model.worker = nil; model.current = nil; model.runID = UUID() }
            }
        }
    }
    func cancel() { worker?.cancel(); previewTask?.cancel(); previewTask = nil; previewID = UUID(); previewing = false }
    func exportManifest() { do { try FileActions.save(Data(lastManifest.utf8), name: "batch-file-results.csv", type: .commaSeparatedText) } catch { self.error = error.localizedDescription } }
    func statusText(_ row: BatchFileDisplayRow) -> String {
        if let result = results[row.id] { return result.message }
        if running && current?.id == row.id { return "处理中" }
        return row.previewStatus?.message ?? "待预览"
    }
    func statusColor(_ row: BatchFileDisplayRow) -> Color {
        if let result = results[row.id] {
            switch result.status { case .completed: return .green; case .failed, .copiedOnly: return .red; case .cancelled: return .orange; case .skipped: return .secondary }
        }
        if let status = row.previewStatus, case .blocked = status { return .red }
        return row.previewStatus == .ready ? .accentColor : .secondary
    }
}

struct BatchFileToolView: View {
    @ObservedObject var model: BatchFileToolModel
    @State private var dropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        BoundedToolWorkspace(spacing: 12, minimumWorkspaceHeight: 200) {
            VStack(alignment: .leading, spacing: 12) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Picker("动作", selection: $model.action) { ForEach(BatchFileAction.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).frame(width: 260)
                            Spacer(minLength: 8)
                            Button { model.chooseFiles() } label: { Label("添加文件", systemImage: "plus") }
                        }
                        if model.action != .rename {
                            HStack { Button("目标目录…") { model.chooseDirectory() }; Text(model.directory?.path ?? "请选择复制或移动的目标目录").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        }
                        Divider()
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                            field("前缀", placeholder: "名称前添加", text: $model.naming.prefix)
                            field("后缀", placeholder: "扩展名前添加", text: $model.naming.suffix)
                            field("查找", placeholder: "名称中的字面文本", text: $model.naming.find)
                            field("替换", placeholder: "替换为（可留空）", text: $model.naming.replacement)
                        }
                        HStack(spacing: 10) {
                            Toggle("序号", isOn: $model.naming.numbered).toggleStyle(.checkbox).fixedSize()
                            TextField("起始", text: $model.sequenceStart).textFieldStyle(.roundedBorder).frame(width: 70).help("起始序号").disabled(!model.naming.numbered)
                            Picker("补零", selection: $model.naming.sequenceWidth) { ForEach(1...8, id: \.self) { Text("\($0) 位").tag($0) } }.frame(width: 120).disabled(!model.naming.numbered)
                            TextField("分隔符", text: $model.naming.separator).textFieldStyle(.roundedBorder).frame(width: 60).help("原名称与序号之间的分隔符").disabled(!model.naming.numbered)
                            TextField("统一基础名（留空保留原名）", text: $model.naming.baseName).textFieldStyle(.roundedBorder)
                        }
                        Text("按列表顺序编号，原扩展名保留。重叠目标或循环交换名称需分批处理。").font(.caption2).foregroundStyle(.secondary)
                    }.disabled(model.busy)
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                HStack(spacing: 10) {
                    Text("\(model.rows.count) 个文件").font(.headline)
                    if let plan = model.plan { Text("可执行 \(plan.readyCount) · 冲突 \(plan.blockedCount)").font(.caption).foregroundStyle(plan.blockedCount > 0 ? Color.red : .secondary) }
                    Spacer(minLength: 8)
                    if model.previewing { ProgressView().controlSize(.small); Text("预览中…").font(.caption).foregroundStyle(.secondary); Button("取消预览") { model.cancel() } }
                    Button("按名称排序") { model.sortFiles() }.disabled(model.busy || model.rows.isEmpty)
                    Button("移除选中") { model.removeSelected() }.disabled(model.busy || model.selectedID == nil)
                    Button("清空") { model.clear() }.disabled(model.busy || model.rows.isEmpty)
                }
            }
        } workspace: {
            VStack(spacing: 0) {
                HStack(spacing: 12) { Text("源文件").frame(maxWidth: .infinity, alignment: .leading); Text("→").frame(width: 20); Text("目标文件").frame(maxWidth: .infinity, alignment: .leading); Text("状态").frame(width: 115, alignment: .leading) }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                ZStack {
                    List(selection: $model.selectedID) {
                        ForEach(model.rows) { row in
                            HStack(spacing: 12) {
                                fileLabel(row.source).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "arrow.right").foregroundStyle(.tertiary).frame(width: 20)
                                if let target = row.destination { fileLabel(target).frame(maxWidth: .infinity, alignment: .leading) }
                                else { Text("先预览目标").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading) }
                                Text(model.statusText(row)).font(.caption).foregroundStyle(model.statusColor(row)).lineLimit(2).frame(width: 115, alignment: .leading).help(model.statusText(row))
                            }.padding(.vertical, 5).tag(row.id)
                        }
                    }.listStyle(.inset).frame(minHeight: 0, maxHeight: .infinity)
                    if model.rows.isEmpty {
                        VStack(spacing: 10) { Image(systemName: "doc.on.doc").font(.system(size: 32)).foregroundStyle(.secondary); Text("拖入文件，或点击“添加文件”").font(.headline); Text("先预览，再执行所选动作").font(.caption).foregroundStyle(.secondary) }.allowsHitTesting(false)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropTarget ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: dropTarget ? 2 : 1))
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget) { providers in
                guard !model.busy else { return false }
                for provider in providers { provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in guard let url = FileToolDrop.url(from: item) else { return }; Task { @MainActor in model.addFiles([url]) } } }
                return true
            }
        } footer: {
            VStack(alignment: .leading, spacing: 12) {
                if let selected = model.selected {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("源：\(selected.source.path)").lineLimit(1).truncationMode(.middle)
                        if let target = selected.destination { Text("目标：\(target.path)").lineLimit(1).truncationMode(.middle) }
                        Text(model.statusText(selected)).foregroundStyle(model.statusColor(selected)).fixedSize(horizontal: false, vertical: true)
                    }.font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if model.running {
                    HStack(spacing: 12) { ProgressView(value: model.totalFraction); Text("\(model.results.count) / \(model.rows.count)").font(.caption).monospacedDigit(); Button("取消") { model.cancel() } }
                } else if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    CopyFeedbackButton(text: model.lastManifest, title: "复制结果").help("保留最近一次执行结果，修改规则或清空文件列表不会清除结果清单")
                    Button("导出清单") { model.exportManifest() }.disabled(model.lastManifest.isEmpty).help("导出最近一次执行结果")
                    Spacer(minLength: 8)
                    Button("预览") { model.preview() }.disabled(model.busy || model.rows.isEmpty)
                    Button("执行\(model.action.rawValue)") { model.execute() }.buttonStyle(.borderedProminent).disabled(!model.canExecute)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dropTarget)
    }
    private func field(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) { Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 28); TextField(placeholder, text: text).textFieldStyle(.roundedBorder) }
    }
    private func fileLabel(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle); Text(url.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }.help(url.path)
    }
}
