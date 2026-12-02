import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

enum FileToolDrop {
    static func url(from item: NSSecureCoding?) -> URL? {
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        if let url = item as? NSURL { return url as URL }
        return nil
    }
}

struct FileHashEntry: Identifiable {
    enum Status { case pending, processing, done, cancelled, failed }
    let id = UUID()
    let url: URL
    var byteCount: UInt64 = 0
    var processed: UInt64 = 0
    var digest = ""
    var algorithm: FileDigestAlgorithm?
    var status: Status = .pending
    var error: String?
    var fraction: Double { byteCount == 0 ? 0 : min(1, Double(processed) / Double(byteCount)) }
}

@MainActor
private final class FileHashWeakOwner {
    weak var value: FileHashToolModel?
    init(_ value: FileHashToolModel) { self.value = value }
}

@MainActor
final class FileHashToolModel: ObservableObject {
    @Published var algorithm: FileDigestAlgorithm = .sha256
    @Published var entries: [FileHashEntry] = []
    @Published var expectedDigest = ""
    @Published var selectedID: UUID?
    @Published var error: String?
    @Published private(set) var running = false
    private var worker: Task<Void, Never>?
    private var runID = UUID()
    deinit { worker?.cancel() }

    var selected: FileHashEntry? { entries.first { $0.id == selectedID } }
    var completedCount: Int { entries.filter { $0.status == .done }.count }
    var manifest: String {
        let header = "algorithm,hash,bytes,path,status\n"
        return header + entries.map { row in
            [row.algorithm?.rawValue ?? algorithm.rawValue, row.digest, String(row.byteCount), row.url.path, statusText(row)]
                .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
        }.joined(separator: "\n")
    }
    var verification: (text: String, valid: Bool)? {
        guard !expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let selected, selected.status == .done, let usedAlgorithm = selected.algorithm else { return ("请选择一个计算完成的文件", false) }
        do {
            let normalized = try FileTools.normalizedDigest(expectedDigest, algorithm: usedAlgorithm)
            let valid = normalized == selected.digest
            return (valid ? "摘要一致" : "摘要不一致", valid)
        } catch { return (error.localizedDescription, false) }
    }

    func chooseFiles() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.allowsMultipleSelection = true; panel.prompt = "添加文件"
        guard panel.runModal() == .OK else { return }; addFiles(panel.urls)
    }
    func addFiles(_ urls: [URL]) {
        guard !running else { return }
        error = nil
        for url in urls {
            guard !entries.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { continue }
            do {
                let reader = try FileHexReader(url: url)
                var entry = FileHashEntry(url: url); entry.byteCount = reader.size
                entries.append(entry); if selectedID == nil { selectedID = entry.id }
            } catch { self.error = "\(url.lastPathComponent)：\(error.localizedDescription)" }
        }
    }
    func removeSelected() { guard !running else { return }; entries.removeAll { $0.id == selectedID }; selectedID = entries.first?.id }
    func clear() { guard !running else { return }; entries.removeAll(); selectedID = nil; error = nil }
    func cancel() { worker?.cancel() }
    func start() {
        guard !running, !entries.isEmpty else { return }
        running = true; error = nil
        for index in entries.indices { entries[index].status = .pending; entries[index].digest = ""; entries[index].processed = 0; entries[index].error = nil; entries[index].algorithm = algorithm }
        let items = entries.map { ($0.id, $0.url) }; let algorithm = algorithm; let token = UUID(); runID = token
        let owner = FileHashWeakOwner(self)
        worker = Task.detached(priority: .userInitiated) {
            for (id, url) in items {
                if Task.isCancelled { break }
                await MainActor.run { owner.value?.update(id, token: token) { $0.status = .processing } }
                do {
                    var lastUpdate = Date.distantPast
                    let result = try FileTools.hashFile(at: url, algorithm: algorithm, shouldCancel: { Task.isCancelled }) { done, total in
                        let now = Date()
                        guard done == total || now.timeIntervalSince(lastUpdate) >= 0.08 else { return }
                        lastUpdate = now
                        Task { @MainActor in
                            owner.value?.update(id, token: token) { row in
                                guard row.status == .processing else { return }; row.processed = done; row.byteCount = total
                            }
                        }
                    }
                    await MainActor.run { owner.value?.update(id, token: token) { $0.status = .done; $0.digest = result.digest; $0.byteCount = result.byteCount; $0.processed = result.byteCount } }
                } catch {
                    let wasCancelled = error as? FileToolsError == .cancelled
                    let message = error.localizedDescription
                    await MainActor.run { owner.value?.update(id, token: token) { $0.status = wasCancelled ? .cancelled : .failed; $0.error = message } }
                }
            }
            await MainActor.run {
                guard let model = owner.value, model.runID == token else { return }
                for index in model.entries.indices where model.entries[index].status == .pending { model.entries[index].status = .cancelled }
                model.running = false; model.worker = nil
            }
        }
    }
    private func update(_ id: UUID, token: UUID, change: (inout FileHashEntry) -> Void) {
        guard runID == token, let index = entries.firstIndex(where: { $0.id == id }) else { return }; change(&entries[index])
    }
    func export() { do { try FileActions.save(Data(manifest.utf8), name: "file-hashes.csv", type: .commaSeparatedText) } catch { self.error = error.localizedDescription } }
    func statusText(_ row: FileHashEntry) -> String {
        switch row.status { case .pending: return "待计算"; case .processing: return "计算中 \(Int(row.fraction * 100))%"; case .done: return "已完成"; case .cancelled: return "已取消"; case .failed: return row.error ?? "读取失败" }
    }
}

struct FileHashToolView: View {
    @ObservedObject var model: FileHashToolModel
    @State private var dropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        BoundedToolWorkspace(spacing: 14, minimumWorkspaceHeight: 210) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    HStack(spacing: 12) {
                        Button { model.chooseFiles() } label: { Label("添加文件", systemImage: "plus") }.disabled(model.running)
                        Picker("算法", selection: $model.algorithm) { ForEach(FileDigestAlgorithm.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 200).disabled(model.running)
                        Spacer(minLength: 8)
                        if model.running { ProgressView().controlSize(.small); Button("取消") { model.cancel() } }
                        else { Button("计算哈希") { model.start() }.buttonStyle(.borderedProminent).disabled(model.entries.isEmpty) }
                    }
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    Text("文件").font(.headline)
                    Text("\(model.entries.count) 个 · 已完成 \(model.completedCount) 个").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("移除选中") { model.removeSelected() }.disabled(model.running || model.selectedID == nil)
                    Button("清空") { model.clear() }.disabled(model.running || model.entries.isEmpty)
                }
            }
        } workspace: {
            ZStack {
                List(selection: $model.selectedID) {
                    ForEach(model.entries) { row in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Label(row.url.lastPathComponent, systemImage: "doc").font(.callout.weight(.medium)).lineLimit(1)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: row.byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                                Text(model.statusText(row)).font(.caption).foregroundStyle(row.status == .failed ? Color.red : .secondary).lineLimit(1).frame(maxWidth: 180, alignment: .trailing)
                            }
                            if row.status == .processing { ProgressView(value: row.fraction).progressViewStyle(.linear) }
                            if !row.digest.isEmpty {
                                HStack(alignment: .top) {
                                    Text(row.digest).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).help(row.digest)
                                    CopyFeedbackButton(text: row.digest, title: "复制摘要", iconOnly: true).buttonStyle(.borderless)
                                }
                            }
                            Text(row.url.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }.padding(.vertical, 7).tag(row.id)
                    }
                }.listStyle(.inset).frame(minHeight: 0, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 10))
                if model.entries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.badge.plus").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text("拖入文件，或点击“添加文件”").font(.headline)
                        Text("支持批量计算与大文件，使用分块读取").font(.caption).foregroundStyle(.secondary)
                    }.allowsHitTesting(false)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropTarget ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: dropTarget ? 2 : 1))
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget) { providers in
                guard !model.running else { return false }
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        guard let url = FileToolDrop.url(from: item) else { return }; Task { @MainActor in model.addFiles([url]) }
                    }
                }
                return true
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Text("摘要校验").font(.headline); Spacer(); Text(model.selected?.url.lastPathComponent ?? "先选择文件").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        TextField("粘贴期望摘要，与选中文件的结果比较", text: $model.expectedDigest).textFieldStyle(.roundedBorder).font(.system(.callout, design: .monospaced))
                        if let result = model.verification { Label(result.text, systemImage: result.valid ? "checkmark.circle.fill" : "exclamationmark.circle").font(.caption).foregroundStyle(result.valid ? Color.green : .orange) }
                    }
                }
                HStack {
                    Text("MD5 / SHA-1 可用于兼容校验；安全用途建议 SHA-256 或更高。").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    CopyFeedbackButton(text: model.entries.isEmpty ? "" : model.manifest, title: "复制清单")
                    Button("导出 CSV") { model.export() }.disabled(model.entries.isEmpty)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dropTarget)
    }
}
